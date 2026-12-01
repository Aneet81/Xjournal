begin;
-- Same policy for every signed-in account, shared with retained voice reservations.
-- Apply only while new admission is paused; do not convert an in-flight unlimited call.
do $$begin
 if exists(select 1 from journal_private.service_control where allow_new) or exists(select 1 from journal_private.call_controls where state not in ('closed','rejected')) then
  raise exception 'Pause admission and resolve active calls before voice policy cutover';
 end if;
end $$;
update journal_private.talk_voice_limits set owner_seconds=600,global_seconds=18000 where singleton;
alter table journal_private.talk_voice_reservations add constraint talk_voice_owner_reservation unique(owner_id,id);
alter table journal_private.call_controls add column voice_reservation uuid,add column voice_deadline timestamptz,add column voice_budget_hold boolean not null default false;
alter table journal_private.call_controls add constraint call_voice_owner_reservation foreign key(user_id,voice_reservation) references journal_private.talk_voice_reservations(owner_id,id);
create or replace function public.reserve_talk_voice(p_owner uuid, p_talk uuid default null) returns jsonb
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
  if exists(select 1 from journal_private.call_controls where voice_budget_hold) then return jsonb_build_object('status','denied');end if;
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
create or replace function public.begin_journal_call(p_owner uuid,p_talk uuid,p_session uuid,p_consent uuid,p_controller uuid,p_hash text,p_client_lease boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls; host text; budget jsonb;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 perform pg_advisory_xact_lock(6190421);
 if not journal_internal.shared_text_authorized(p_owner,p_session,p_consent) then raise exception 'Permission changed' using errcode='42501';end if;
 if not exists(select 1 from journal_private.service_control where allow_new) then raise exception 'New service admission paused';end if;
 select host_group into strict host from journal_private.service_instances where id=p_controller and kind='supervisor' and heartbeat>now()-interval '30 seconds';
 if not exists(select 1 from journal_private.service_instances where kind='watchdog' and host_group<>host and heartbeat>now()-interval '30 seconds') then raise exception 'Independent watchdog unavailable';end if;
 insert into journal_private.call_controls(user_id,talk_id,session_id,consent_id,request_hash,controller,client_lease)
 values(p_owner,p_talk,p_session,p_consent,p_hash,p_controller,p_client_lease) on conflict do nothing returning * into c;
 if not found then return null;end if; -- Never recreate a paid call on replay.
 budget:=public.reserve_talk_voice(p_owner,p_talk);
 if budget->>'status'<>'reserved' then raise exception 'Daily voice allowance unavailable';end if;
 update journal_private.call_controls set voice_reservation=(budget->>'id')::uuid,voice_deadline=(budget->>'deadline')::timestamptz
  where user_id=p_owner and talk_id=p_talk returning * into c;
 return to_jsonb(c);
end $$;
create or replace function public.update_journal_call(p_owner uuid,p_talk uuid,p_claim uuid,p_action text,p_provider text default null,p_seconds numeric default null) returns boolean
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 perform pg_advisory_xact_lock(6190421);
 select * into strict c from journal_private.call_controls where user_id=p_owner and talk_id=p_talk for update;
 if c.claim<>p_claim or c.state in ('closed','rejected') then return false;end if;
 if p_action='touch' then
  if c.heartbeat<=now()-interval '45 seconds' or not journal_internal.shared_text_authorized(c.user_id,c.session_id,c.consent_id) or (c.client_lease and c.client_until<=now()) or (c.voice_deadline is not null and c.voice_deadline<=clock_timestamp()) then return false;end if;
 elsif p_action='provider' then
  if c.state<>'starting' or c.provider_id is not null or p_provider is null then return false;end if;
 elsif p_action='open' then
  if c.state<>'starting' or c.provider_id is null or not journal_internal.shared_text_authorized(c.user_id,c.session_id,c.consent_id) or (c.voice_deadline is not null and c.voice_deadline<=clock_timestamp()) then return false;end if;
 elsif p_action='closed' then
  if c.provider_id is null then return false;end if;
 elsif p_action='rejected' then
  if c.state<>'starting' or c.provider_id is not null then return false;end if;
 elsif p_action not in ('closing','closed','unknown','usage') then return false;
 end if;
 if p_action='closed' then return public.record_journal_call_terminal(p_owner,p_talk,c.provider_id,p_seconds,c.setup_claim);end if;
 if p_action='usage' and (p_seconds is null or p_seconds<coalesce(c.seconds,0)) then return false;end if;
 update journal_private.call_controls set heartbeat=now(),provider_id=case when p_action='provider' then p_provider else provider_id end,
  state=case when p_action in ('open','closing','closed','unknown','rejected') then p_action else state end,
  seconds=case when p_seconds is not null and p_seconds>=coalesce(seconds,0) then p_seconds else seconds end,
  final=(p_action='closed' and p_seconds is not null) where user_id=p_owner and talk_id=p_talk;
 if p_action='rejected' and c.voice_reservation is not null then perform public.settle_talk_voice(c.voice_reservation,0);end if;
 return true;
end $$;
create or replace function public.record_journal_call_terminal(p_owner uuid,p_talk uuid,p_provider text,p_seconds numeric default null,p_setup uuid default null) returns boolean
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 perform pg_advisory_xact_lock(6190421);
 select * into c from journal_private.call_controls where user_id=p_owner and talk_id=p_talk for update;
 if not found then return false;end if;
 if c.provider_id is null and p_setup is not null and c.setup_claim=p_setup and c.state<>'rejected' then
  update journal_private.call_controls set provider_id=p_provider where user_id=p_owner and talk_id=p_talk;
  c.provider_id:=p_provider;
 end if;
 if c.provider_id is distinct from p_provider or p_provider is null or (p_seconds is not null and (p_seconds<coalesce(c.seconds,0) or p_seconds>1000000000000)) then return false;end if;
 -- No usage counter: charge the full allowance conservatively, never pretend billing is final.
 -- Counter beyond the grant remains unsettled for review, blocking another reservation.
 if c.voice_reservation is not null and p_seconds is not null and
  (p_seconds>(select reserved_seconds from journal_private.talk_voice_reservations where id=c.voice_reservation)
   or (c.final and p_seconds is distinct from c.seconds)) then
  update journal_private.call_controls set voice_budget_hold=true where user_id=p_owner and talk_id=p_talk;
  update journal_private.talk_voice_reservations set used_seconds=null where id=c.voice_reservation and owner_id=p_owner;
 elsif c.voice_reservation is not null and not c.voice_budget_hold then
  update journal_private.talk_voice_reservations set used_seconds=case when p_seconds is null then coalesce(used_seconds,reserved_seconds) else ceil(p_seconds)::integer end
   where id=c.voice_reservation and owner_id=p_owner and (p_seconds is null or p_seconds<=reserved_seconds);
 end if;
 update journal_private.call_controls set state='closed' ,heartbeat=now(),seconds=coalesce(p_seconds,seconds),final=(final or p_seconds is not null) where user_id=p_owner and talk_id=p_talk;
 return true;
end $$;
create or replace function public.journal_call_state(p_owner uuid,p_talk uuid,p_claim uuid) returns jsonb
language sql volatile security definer set search_path='' as $$
 select jsonb_build_object('state',state,'valid',journal_internal.shared_text_authorized(user_id,session_id,consent_id) and (not client_lease or client_until>now()) and (voice_deadline is null or voice_deadline>clock_timestamp()) and exists(select 1 from journal_private.service_instances watchdog join journal_private.service_instances primary_host on primary_host.id=controller where watchdog.kind='watchdog' and watchdog.host_group<>primary_host.host_group and watchdog.heartbeat>now()-interval '30 seconds')) from journal_private.call_controls where user_id=p_owner and talk_id=p_talk and claim=p_claim;
$$;
-- Only common policy values are exposed; no other user's usage or identity.
create or replace function public.journal_service_readiness() returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('durableWork',1,'supervisedCalls',1,'dailyVoiceSecondsPerUser',owner_seconds,'dailyVoiceSecondsShared',global_seconds,'voiceResetTimeZone','UTC','allowNew',
  exists(select 1 from journal_private.service_control where allow_new) and
  exists(select 1 from journal_private.service_instances primary_host join journal_private.service_instances watchdog on watchdog.host_group<>primary_host.host_group
   where primary_host.kind='supervisor' and watchdog.kind='watchdog' and primary_host.host_group<>watchdog.host_group and primary_host.heartbeat>now()-interval '30 seconds' and watchdog.heartbeat>now()-interval '30 seconds')) from journal_private.talk_voice_limits where singleton;
$$;
commit;
