-- Deployment evidence is tracked in docs/STATUS.md. Requires verified export, replacement client, idle/clean outbox,
-- and exact-scope action-time approval. Preserve all journal/findings/profile rows.
-- Run transactionally. No CASCADE and no empty compatibility views.
lock table public.conversations, public.transcript_fragments, public.daily_conversations,
 public.journal_contributions, public.session_conversations, public.session_contributions,
 public.journal_entries, public.daily_findings, public.profile_decisions, public.import_batches in access exclusive mode;

create schema if not exists journal_internal;
revoke all on schema journal_internal from public,anon;
grant usage on schema journal_internal to authenticated;
create table journal_internal.retired_voice_sessions (
 user_id uuid not null references auth.users(id), session_id uuid not null,
 retired_at timestamptz not null default now(), primary key(user_id,session_id)
);
alter table journal_internal.retired_voice_sessions enable row level security;
revoke all on journal_internal.retired_voice_sessions from public,anon,authenticated;
grant select on journal_internal.retired_voice_sessions to authenticated;
create policy owner_read on journal_internal.retired_voice_sessions for select to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner());
-- Only identities, no words. Prevent offline/older clients resurrecting retired data.
insert into journal_internal.retired_voice_sessions(user_id,session_id)
 select user_id,record_key::uuid from public.conversations c
 where not exists(select 1 from public.session_conversations s where s.user_id=c.user_id
 and s.record_key=lower(c.record_key) and s.payload->>'schemaVersion'='4')
 union select user_id,record_key::uuid from public.session_conversations where payload->>'schemaVersion'='3';

do $$ begin
 if exists(select 1 from public.session_conversations where coalesce(payload->>'schemaVersion','') not in ('3','4')) then
  raise exception 'Unknown raw format: retirement refused'; end if;
 if exists(select 1 from public.import_batches) then raise exception 'Import bookkeeping is not empty: retirement refused'; end if;
end $$;
-- Final receipt table remains active; only receipts for retired raw test sources go.
delete from public.session_contributions r using journal_internal.retired_voice_sessions t
 where r.user_id=t.user_id and r.session_key=t.session_id::text;
delete from public.session_conversations s using journal_internal.retired_voice_sessions t
 where s.user_id=t.user_id and s.record_key=t.session_id::text;
create or replace function public.validate_session_document(s jsonb) returns void
language plpgsql security invoker set search_path='' as $$
declare sid text:=s->>'conversationID'; d date; off bigint;
begin
 if jsonb_typeof(s) is distinct from 'object' or s->>'schemaVersion' is distinct from '4' or jsonb_typeof(s->'schemaVersion') is distinct from 'number' or
    not (s ?& array['schemaVersion','conversationID','revision','dayKey','startedAt','state','transcript']) or
    exists(select 1 from jsonb_object_keys(s) k where k not in ('schemaVersion','conversationID','revision','dayKey','startedAt','endedAt','state','transcript','recoveryStartUTF8')) or
    jsonb_typeof(s->'conversationID') is distinct from 'string' or
    sid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or
    jsonb_typeof(s->'transcript') is distinct from 'string' or
    jsonb_typeof(s->'revision') is distinct from 'number' or (s->>'revision')::numeric<1 or
    (s->>'revision')::numeric>9223372036854775807 or trunc((s->>'revision')::numeric)<>(s->>'revision')::numeric or
    jsonb_typeof(s->'dayKey') is distinct from 'string' or
    jsonb_typeof(s->'startedAt') is distinct from 'number' or abs((s->>'startedAt')::numeric)>1.7976931348623157e308 or
    s->>'state' is null or s->>'state' not in ('capturing','ended','interrupted') then
  raise exception 'Invalid full transcript package' using errcode='23514';
 end if;
 d:=(s->>'dayKey')::date;
 if d::text<>s->>'dayKey' or
    s->>'state'='ended' and jsonb_typeof(s->'endedAt') is distinct from 'number' or
    s ? 'endedAt' and (jsonb_typeof(s->'endedAt') is distinct from 'number' or
     abs((s->>'endedAt')::numeric)>1.7976931348623157e308 or (s->>'endedAt')::numeric<(s->>'startedAt')::numeric) then
  raise exception 'Invalid session date/status' using errcode='23514';
 end if;
 if s ? 'recoveryStartUTF8' then
  if jsonb_typeof(s->'recoveryStartUTF8') is distinct from 'number' or
     (s->>'recoveryStartUTF8')::numeric<0 or
     (s->>'recoveryStartUTF8')::numeric>octet_length(s->>'transcript') or
     trunc((s->>'recoveryStartUTF8')::numeric)<>(s->>'recoveryStartUTF8')::numeric then
   raise exception 'Invalid recovery boundary' using errcode='23514';
  end if;
  off:=(s->>'recoveryStartUTF8')::bigint;
  if off>0 and get_byte(convert_to(s->>'transcript','UTF8'),off::int-1)<>10 then
   raise exception 'Recovery must follow the live transcript separator' using errcode='23514';
  end if;
  perform convert_from(substring(convert_to(s->>'transcript','UTF8') from 1 for off::int),'UTF8');
  perform convert_from(substring(convert_to(s->>'transcript','UTF8') from off::int+1),'UTF8');
 end if;
end $$;
revoke all on function public.validate_session_document(jsonb) from public,anon;
grant execute on function public.validate_session_document(jsonb) to authenticated;

create or replace function public.checkpoint_session_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); sid text; prior jsonb; rev bigint;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 perform public.validate_session_document(session_payload);
 if exists(select 1 from journal_internal.retired_voice_sessions where user_id=uid and session_id=(session_payload->>'conversationID')::uuid) then
  raise exception 'This historical test session was retired; it cannot be uploaded again' using errcode='23514';
 end if;
 if expected_revision is null or expected_revision<0 then raise exception 'Expected revision required' using errcode='23514'; end if;
 sid:=session_payload->>'conversationID'; rev:=(session_payload->>'revision')::bigint;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'turn_session'||(sid::uuid)::text,0));
 select payload into prior from public.session_conversations where user_id=uid and record_key=(sid::uuid)::text for update;
 if prior=session_payload then return jsonb_build_object('conversationID',sid,'revision',rev); end if;
 if coalesce((prior->>'revision')::bigint,0)<>expected_revision or rev<=expected_revision then
  raise exception 'Stale session checkpoint' using errcode='40001';
 end if;
 insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
 values(uid,(sid::uuid)::text,(session_payload->>'dayKey')::date,sid,session_payload,rev)
 on conflict(user_id,record_key) do update set payload=excluded.payload,revision=excluded.revision,updated_at=now();
 return jsonb_build_object('conversationID',sid,'revision',rev);
end $$;
revoke all on function public.checkpoint_session_conversation(jsonb,bigint) from public,anon;
grant execute on function public.checkpoint_session_conversation(jsonb,bigint) to authenticated;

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
  if t not in ('journal_entries','daily_findings','session_contributions','profile_decisions') then raise exception 'Unknown record type'; end if;
  d := (r->>'day_key')::date;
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
 return result;
end $$;
revoke all on function public.sync_journal_records(jsonb) from public, anon;
grant execute on function public.sync_journal_records(jsonb) to authenticated;

-- Deny direct INSERT resurrection as well as checkpoint RPC retries.
create function journal_internal.reject_retired_voice_session() returns trigger
language plpgsql security invoker set search_path='' as $$ begin
 if exists(select 1 from journal_internal.retired_voice_sessions where user_id=new.user_id and session_id=new.record_key::uuid) then
  raise exception 'Historical test session retired' using errcode='23514'; end if;
 return new;
end $$;
revoke all on function journal_internal.reject_retired_voice_session() from public,anon,authenticated;
create trigger reject_retired_session before insert or update on public.session_conversations
 for each row execute function journal_internal.reject_retired_voice_session();

-- Explicit objects only; an unexpected catalog dependency aborts the transaction.
drop table public.transcript_fragments,public.journal_contributions,public.conversations,
 public.daily_conversations,public.import_batches restrict;
drop function public.checkpoint_legacy_session_conversation(jsonb,bigint);
drop function public.checkpoint_daily_conversation(jsonb,bigint);
drop function public.reconcile_daily_conversation_sources(jsonb,bigint,bigint);
drop function public.refresh_daily_conversation(date);
drop function public.retain_staged_turn_sessions();
drop function public.preserve_voice_sources();
drop function public.preserve_session_identity();
drop function public.validate_daily_turn_sources(jsonb,jsonb);
drop function public.validate_daily_turn_checkpoint_shape(jsonb,bigint);
drop function public.validate_legacy_session_document(jsonb);

create function public.retired_voice_session_ids() returns jsonb
language plpgsql security invoker set search_path='' as $$ begin
 if auth.uid() is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 return (select coalesce(jsonb_agg(session_id::text order by session_id),'[]'::jsonb)
 from journal_internal.retired_voice_sessions where user_id=auth.uid());
end $$;
revoke all on function public.retired_voice_session_ids() from public,anon;
grant execute on function public.retired_voice_session_ids() to authenticated;
