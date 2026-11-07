-- Durable user profile decisions; derived scans/timing/audio are not part of this payload.
-- Additive: no existing row, legacy table, Auth setting or credential is changed.
create table public.profile_decisions (
 user_id uuid not null references auth.users(id),
 record_key text not null check(record_key='profile'),
 day_key date check(day_key is null), conversation_key text check(conversation_key is null),
 payload jsonb not null,
 revision bigint not null default 1 check(revision>0), updated_at timestamptz not null default now(),
 primary key(user_id,record_key),
 check(jsonb_typeof(payload)='object' and octet_length(payload::text)<=1048576),
 check(payload ?& array['version','owner','useInTalk','automaticEnabled','items','reviewedPairs','automaticOverrides']),
 check(payload->'version'='1'::jsonb),
 check(jsonb_typeof(payload->'owner')='string' and lower(payload->>'owner')='account:'||user_id::text),
 check(jsonb_typeof(payload->'useInTalk')='boolean' and jsonb_typeof(payload->'automaticEnabled')='boolean'),
 check(jsonb_typeof(payload->'items')='array' and jsonb_typeof(payload->'reviewedPairs')='array' and jsonb_typeof(payload->'automaticOverrides')='object'),
 check(payload-array['version','owner','useInTalk','automaticEnabled','items','reviewedPairs','automaticOverrides']='{}'::jsonb)
);
alter table public.profile_decisions enable row level security;
revoke all on public.profile_decisions from public,anon,authenticated;
grant select,insert,update on public.profile_decisions to authenticated;
create policy profile_decisions_read on public.profile_decisions for select to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner());
create policy profile_decisions_insert on public.profile_decisions for insert to authenticated
 with check(user_id=(select auth.uid()) and public.is_journal_owner());
create policy profile_decisions_update on public.profile_decisions for update to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner())
 with check(user_id=(select auth.uid()) and public.is_journal_owner());

create function public.guard_profile_decision_revision() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='INSERT' and new.revision<>1 and not exists(select 1 from public.profile_decisions where user_id=new.user_id and record_key=new.record_key) then raise exception 'Initial profile revision must be one' using errcode='40001'; end if;
 if tg_op='UPDATE' then
  if new.user_id<>old.user_id or new.record_key<>old.record_key then raise exception 'Profile owner identity is immutable' using errcode='23514'; end if;
  if (new.payload is distinct from old.payload and new.revision<>old.revision+1) or
     (new.payload is not distinct from old.payload and new.revision<>old.revision) then
   raise exception 'Profile revision conflict' using errcode='40001';
  end if;
 end if;
 return new;
end $$;
revoke all on function public.guard_profile_decision_revision() from public,anon,authenticated;
create trigger validate_profile_revision before insert or update on public.profile_decisions
 for each row execute function public.guard_profile_decision_revision();

-- Reuse the existing serialized owner-scoped compare-and-swap writer. Only its allowlist changes.
create or replace function public.sync_journal_records(records jsonb) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare r jsonb; t text; existing jsonb; rev bigint; result jsonb := '[]'; uid uuid := auth.uid(); touched date[] := '{}'; d date; old_day date; old_conversation text;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if jsonb_typeof(records) <> 'array' or jsonb_array_length(records) > 100 then raise exception 'Invalid batch'; end if;
 -- Serialize this owner's bounded batch, including absent daily rows; no cross-day lock inversion.
 perform pg_advisory_xact_lock(hashtextextended(uid::text || 'voice_sync',0));
 for r in select value from jsonb_array_elements(records) loop
  if not (r ? 'expected_revision') or jsonb_typeof(r->'expected_revision') <> 'number' or (r->>'expected_revision')::bigint < 0 then raise exception 'Expected revision required'; end if;
  t := r->>'table';
  if t not in ('journal_entries','daily_findings','conversations','transcript_fragments','journal_contributions','session_contributions','import_batches','profile_decisions') then raise exception 'Unknown record type'; end if;
  d := (r->>'day_key')::date;
  if t='transcript_fragments' then
   select day_key into d from public.conversations where user_id=uid and record_key=r->>'conversation_key';
  end if;
  if t in ('conversations','transcript_fragments') and d is not null then touched:=array_append(touched,d); end if;
  -- Serialize creation/update of this owner + record, including the absent-row case.
  perform pg_advisory_xact_lock(hashtextextended(uid::text || t || (r->>'record_key'),0));
  existing := null; rev := null; old_day := null; old_conversation := null;
  execute format('select payload, revision, day_key, conversation_key from public.%I where user_id=$1 and record_key=$2 for update',t) into existing,rev,old_day,old_conversation using uid,r->>'record_key';
  if existing is not null and (old_day is distinct from (r->>'day_key')::date or old_conversation is distinct from r->>'conversation_key') then
   raise exception 'Record date/session identity cannot be replaced' using errcode='23514';
  end if;
  if existing is not null and existing = r->'payload' then
   result := result || jsonb_build_array(jsonb_build_object('table',t,'record_key',r->>'record_key','revision',rev));
   continue;
  end if;
  if coalesce(rev,0) <> (r->>'expected_revision')::bigint then raise exception 'Cloud conflict in %; refresh before retrying',t using errcode='40001'; end if;
  execute format('insert into public.%I(user_id,record_key,day_key,conversation_key,payload,revision) values($1,$2,$3,$4,$5,$6) on conflict(user_id,record_key) do update set payload=excluded.payload, revision=excluded.revision, updated_at=now() returning revision',t)
   into rev using uid,r->>'record_key',(r->>'day_key')::date,r->>'conversation_key',r->'payload',coalesce(rev,0)+1;
  result := result || jsonb_build_array(jsonb_build_object('table',t,'record_key',r->>'record_key','revision',rev));
 end loop;
 for d in select distinct unnest(touched) loop perform public.refresh_daily_conversation(d); end loop;
 return result;
end $$;
revoke all on function public.sync_journal_records(jsonb) from public, anon;
grant execute on function public.sync_journal_records(jsonb) to authenticated;
