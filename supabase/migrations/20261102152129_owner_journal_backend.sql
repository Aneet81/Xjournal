-- Additive, no journal content or credentials. The allowlist is provisioned separately.
create schema if not exists journal_private;
revoke all on schema journal_private from public, anon, authenticated;
create table journal_private.owner_emails (email text primary key check (email = lower(email)));
revoke all on journal_private.owner_emails from public, anon, authenticated;

-- Deliberately narrow privileged lookup: clients cannot read or change the allowlist.
create function public.is_journal_owner() returns boolean
language sql stable security definer set search_path = '' as $$
 select exists (select 1 from auth.users u join journal_private.owner_emails o
 on lower(u.email) = o.email where u.id = (select auth.uid()) and u.email_confirmed_at is not null)
$$;
revoke all on function public.is_journal_owner() from public, anon;
grant execute on function public.is_journal_owner() to authenticated;

do $$
declare t text;
begin
 foreach t in array array['journal_entries','daily_findings','conversations','transcript_fragments','journal_contributions','import_batches'] loop
  execute format('create table public.%I (
   user_id uuid not null references auth.users(id), record_key text not null,
   day_key date, conversation_key text, payload jsonb not null check(jsonb_typeof(payload) = ''object''),
   revision bigint not null default 1 check(revision > 0), updated_at timestamptz not null default now(),
   primary key(user_id,record_key), check(length(record_key) between 1 and 300))',t);
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public, anon, authenticated',t);
  execute format('grant select, insert, update on public.%I to authenticated',t);
  execute format('create policy owner_select on public.%I for select to authenticated using ((select auth.uid()) = user_id and (select public.is_journal_owner()))',t);
  execute format('create policy owner_insert on public.%I for insert to authenticated with check ((select auth.uid()) = user_id and (select public.is_journal_owner()))',t);
  execute format('create policy owner_update on public.%I for update to authenticated using ((select auth.uid()) = user_id and (select public.is_journal_owner())) with check ((select auth.uid()) = user_id and (select public.is_journal_owner()))',t);
 end loop;
end $$;
alter table public.journal_entries add constraint one_day_per_owner unique(user_id,day_key), add check(day_key is not null and record_key = day_key::text);
alter table public.daily_findings add foreign key(user_id,day_key) references public.journal_entries(user_id,day_key), add check(day_key is not null and record_key = day_key::text), add check (payload ?& array['health','wealth','mood','time'] and not payload ?| array['pattern','helped','hurt','nextAction','next_action']);
alter table public.transcript_fragments add foreign key(user_id,conversation_key) references public.conversations(user_id,record_key), add check(conversation_key is not null);
alter table public.journal_contributions add foreign key(user_id,conversation_key) references public.conversations(user_id,record_key), add foreign key(user_id,day_key) references public.journal_entries(user_id,day_key), add unique(user_id,conversation_key), add check(conversation_key is not null);

-- One transaction per bounded upload batch. Server-owned revisions prevent silent overwrites.
-- Identical retries succeed even if an earlier response was lost.
create function public.sync_journal_records(records jsonb) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare r jsonb; t text; existing jsonb; rev bigint; result jsonb := '[]'; uid uuid := auth.uid();
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if jsonb_typeof(records) <> 'array' or jsonb_array_length(records) > 100 then raise exception 'Invalid batch'; end if;
 for r in select value from jsonb_array_elements(records) loop
  t := r->>'table';
  if t not in ('journal_entries','daily_findings','conversations','transcript_fragments','journal_contributions','import_batches') then raise exception 'Unknown record type'; end if;
  -- Serialize creation/update of this owner + record, including the absent-row case.
  perform pg_advisory_xact_lock(hashtextextended(uid::text || t || (r->>'record_key'),0));
  existing := null; rev := null;
  execute format('select payload, revision from public.%I where user_id=$1 and record_key=$2 for update',t) into existing,rev using uid,r->>'record_key';
  if existing is not null and existing = r->'payload' then
   result := result || jsonb_build_array(jsonb_build_object('table',t,'record_key',r->>'record_key','revision',rev));
   continue;
  end if;
  if coalesce(rev,0) <> (r->>'expected_revision')::bigint then raise exception 'Cloud conflict in %; refresh before retrying',t using errcode='40001'; end if;
  execute format('insert into public.%I(user_id,record_key,day_key,conversation_key,payload,revision) values($1,$2,$3,$4,$5,$6) on conflict(user_id,record_key) do update set payload=excluded.payload, revision=excluded.revision, updated_at=now() returning revision',t)
   into rev using uid,r->>'record_key',(r->>'day_key')::date,r->>'conversation_key',r->'payload',coalesce(rev,0)+1;
  result := result || jsonb_build_array(jsonb_build_object('table',t,'record_key',r->>'record_key','revision',rev));
 end loop;
 return result;
end $$;
revoke all on function public.sync_journal_records(jsonb) from public, anon;
grant execute on function public.sync_journal_records(jsonb) to authenticated;
