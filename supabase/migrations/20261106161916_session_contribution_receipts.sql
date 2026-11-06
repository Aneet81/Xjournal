-- Additive organization receipts for compact sessions. Legacy tables/FKs/data stay intact.
create table public.session_contributions (
 user_id uuid not null references auth.users(id), record_key text not null,
 day_key date not null, conversation_key text not null,
 session_key text generated always as (lower(conversation_key)) stored,
 source_revision bigint not null check(source_revision>0),
 payload jsonb not null check(jsonb_typeof(payload)='object'),
 revision bigint not null default 1 check(revision>0), updated_at timestamptz not null default now(),
 primary key(user_id,record_key),
 foreign key(user_id,session_key) references public.session_conversations(user_id,record_key),
 foreign key(user_id,day_key) references public.journal_entries(user_id,day_key),
 check(record_key=conversation_key and conversation_key::uuid::text=session_key),
 check(jsonb_typeof(payload->'conversationID')='string' and payload->>'conversationID'=conversation_key and jsonb_typeof(payload->'dayKey')='string' and payload->>'dayKey'=day_key::text),
 check(payload ?& array['conversationID','dayKey','createdAt','sections','userWords'])
);
alter table public.session_contributions enable row level security;
revoke all on public.session_contributions from public,anon,authenticated;
grant select,insert,update on public.session_contributions to authenticated;
create policy session_receipt_read on public.session_contributions for select to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner());
create policy session_receipt_insert on public.session_contributions for insert to authenticated
 with check(user_id=(select auth.uid()) and public.is_journal_owner());
create policy session_receipt_update on public.session_contributions for update to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner())
 with check(user_id=(select auth.uid()) and public.is_journal_owner());
create index session_contributions_owner_day on public.session_contributions(user_id,day_key);

create function public.guard_session_contribution() returns trigger
language plpgsql security invoker set search_path='' as $$
declare parent_revision bigint;
begin
 if current_user='authenticated' and (new.user_id is distinct from auth.uid() or not public.is_journal_owner()) then
  raise exception 'Owner sign-in required' using errcode='42501';
 end if;
 -- Row lock protects the parent against deletion; closed session payloads are immutable.
 select revision into parent_revision from public.session_conversations
  where user_id=new.user_id and record_key=lower(new.conversation_key) and day_key=new.day_key
   and payload->>'state' in ('ended','interrupted') for key share;
 if parent_revision is null then raise exception 'Closed session source required before receipt' using errcode='23503'; end if;
 new.source_revision:=parent_revision;
 if tg_op='UPDATE' and (new.user_id<>old.user_id or new.record_key<>old.record_key or
    new.conversation_key<>old.conversation_key or new.day_key<>old.day_key) then
  raise exception 'Receipt identity is immutable' using errcode='23514';
 end if;
 return new;
end $$;
revoke all on function public.guard_session_contribution() from public,anon,authenticated;
create trigger validate_session_contribution before insert or update on public.session_contributions
 for each row execute function public.guard_session_contribution();

-- Validate stable metadata even on identical-payload retries.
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
  if t not in ('journal_entries','daily_findings','conversations','transcript_fragments','journal_contributions','session_contributions','import_batches') then raise exception 'Unknown record type'; end if;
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
