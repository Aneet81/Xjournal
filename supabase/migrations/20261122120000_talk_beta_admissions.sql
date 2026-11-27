begin;

create table journal_private.talk_voice_limits (
  singleton boolean primary key check (singleton),
  global_seconds integer not null check (global_seconds between 1 and 86400),
  owner_seconds integer not null check (owner_seconds between 1 and global_seconds)
);
insert into journal_private.talk_voice_limits values (true, 18000, 600);

create table journal_private.talk_voice_reservations (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id),
  talk_id uuid,
  unique (owner_id, talk_id),
  budget_day date not null,
  reserved_seconds integer not null check (reserved_seconds > 0),
  used_seconds integer check (used_seconds between 0 and reserved_seconds),
  deadline timestamptz not null
);
create unique index talk_voice_one_active_owner on journal_private.talk_voice_reservations (owner_id) where used_seconds is null;
create index talk_voice_budget_day on journal_private.talk_voice_reservations (budget_day, owner_id);

create table journal_private.talk_organization_attempts (
  owner_id uuid not null,
  conversation_key text not null,
  revision bigint not null check (revision > 0),
  claim uuid not null default gen_random_uuid(),
  result jsonb,
  primary key (owner_id, conversation_key, revision),
  foreign key (owner_id, conversation_key) references public.session_conversations(user_id, record_key) on delete cascade
);
revoke all on journal_private.talk_voice_limits, journal_private.talk_voice_reservations,
  journal_private.talk_organization_attempts from public, anon, authenticated, service_role;

create function public.reserve_talk_voice(p_owner uuid, p_talk uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  limits journal_private.talk_voice_limits%rowtype;
  instant timestamptz;
  utc_day date;
  available integer;
  reservation journal_private.talk_voice_reservations%rowtype;
begin
  perform pg_catalog.pg_advisory_xact_lock(6190421);
  if p_talk is not null and exists (select 1 from journal_private.talk_voice_reservations where owner_id=p_owner and talk_id=p_talk) then
    return jsonb_build_object('status','denied');
  end if;
  instant := pg_catalog.clock_timestamp();
  utc_day := (instant at time zone 'UTC')::date;
  select * into strict limits from journal_private.talk_voice_limits where singleton;
  -- An unconfirmed prior-day call may still be consuming the new day's budget.
  if exists (
    select 1 from journal_private.talk_voice_reservations
      where used_seconds is null and (owner_id=p_owner or budget_day<utc_day)
  ) then
    return jsonb_build_object('status','denied');
  end if;
  select greatest(0,least(
    limits.global_seconds - coalesce(sum(coalesce(used_seconds,reserved_seconds)),0),
    limits.owner_seconds - coalesce(sum(coalesce(used_seconds,reserved_seconds)) filter (where owner_id=p_owner),0),
    floor(extract(epoch from (((utc_day+1)::timestamp at time zone 'UTC')-instant)))
  ))::integer into available
  from journal_private.talk_voice_reservations where budget_day=utc_day;
  if available=0 then return jsonb_build_object('status','denied'); end if;
  insert into journal_private.talk_voice_reservations(owner_id,talk_id,budget_day,reserved_seconds,deadline)
    values (p_owner,p_talk,utc_day,available,instant+make_interval(secs=>available))
    returning * into reservation;
  return jsonb_build_object('status','reserved','id',reservation.id,'seconds',available,'deadline',reservation.deadline);
end;
$$;

create function public.settle_talk_voice(p_id uuid, p_seconds integer) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(6190421);
  update journal_private.talk_voice_reservations set used_seconds=p_seconds
    where id=p_id and used_seconds is null and p_seconds between 0 and reserved_seconds;
  if found then return true; end if;
  return exists(select 1 from journal_private.talk_voice_reservations where id=p_id and used_seconds=p_seconds);
end;
$$;

create function public.reserve_talk_organization(p_owner uuid,p_conversation uuid,p_revision bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare attempt journal_private.talk_organization_attempts%rowtype;
begin
  perform 1 from public.session_conversations
    where user_id=p_owner and record_key=p_conversation::text and revision=p_revision
    for share;
  if not found then return jsonb_build_object('status','stale'); end if;
  insert into journal_private.talk_organization_attempts(owner_id,conversation_key,revision)
    values(p_owner,p_conversation::text,p_revision) on conflict do nothing returning * into attempt;
  if found then return jsonb_build_object('status','reserved','claim',attempt.claim); end if;
  select * into strict attempt from journal_private.talk_organization_attempts
    where owner_id=p_owner and conversation_key=p_conversation::text and revision=p_revision;
  if attempt.result is null then return jsonb_build_object('status','pending'); end if;
  return jsonb_build_object('status','complete','result',attempt.result);
end;
$$;

create function public.complete_talk_organization(p_owner uuid,p_conversation uuid,p_revision bigint,p_claim uuid,p_result jsonb)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if p_result is null or jsonb_typeof(p_result) <> 'object' or octet_length(p_result::text) > 2097152 then return false; end if;
  update journal_private.talk_organization_attempts set result=p_result
    where owner_id=p_owner and conversation_key=p_conversation::text and revision=p_revision and claim=p_claim and result is null;
  if found then return true; end if;
  return exists(select 1 from journal_private.talk_organization_attempts
    where owner_id=p_owner and conversation_key=p_conversation::text and revision=p_revision and claim=p_claim and result=p_result);
end;
$$;

revoke all on function public.reserve_talk_voice(uuid,uuid), public.settle_talk_voice(uuid,integer),
  public.reserve_talk_organization(uuid,uuid,bigint), public.complete_talk_organization(uuid,uuid,bigint,uuid,jsonb)
  from public, anon, authenticated;
grant execute on function public.reserve_talk_voice(uuid,uuid), public.settle_talk_voice(uuid,integer),
  public.reserve_talk_organization(uuid,uuid,bigint), public.complete_talk_organization(uuid,uuid,bigint,uuid,jsonb) to service_role;
create table journal_private.talk_owner_setup_claims (
  owner_id uuid not null references auth.users(id) on delete cascade,
  talk_id uuid not null,
  primary key (owner_id, talk_id)
);
revoke all on journal_private.talk_owner_setup_claims from public, anon, authenticated, service_role;

create function public.claim_owner_talk_setup(p_owner uuid, p_talk uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  insert into journal_private.talk_owner_setup_claims(owner_id, talk_id)
    values (p_owner, p_talk) on conflict do nothing;
  return found;
end;
$$;
revoke all on function public.claim_owner_talk_setup(uuid,uuid) from public, anon, authenticated;
grant execute on function public.claim_owner_talk_setup(uuid,uuid) to service_role;
commit;
