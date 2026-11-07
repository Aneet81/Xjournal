-- Proposal rehearsal ONLY: not a deployable migration. Synthetic, transaction rollback.
-- Tables move by OID, preserving rows/FKs; empty typed compatibility views expose no archive.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','archive-owner@example.invalid',now()),
 ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','archive-other@example.invalid',now());
insert into journal_private.owner_emails values('archive-owner@example.invalid');
insert into public.journal_entries(user_id,record_key,day_key,payload) values
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','2000-02-01','2000-02-01','{"dayKey":"2000-02-01","journal":"Preserve journal."}');
insert into public.conversations(user_id,record_key,day_key,payload) values
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2000-02-01','{"original":"legacy session"}');
insert into public.transcript_fragments(user_id,record_key,conversation_key,payload) values
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','caption-old','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','{"sequence":0,"text":"Exact old text."}');
insert into public.journal_contributions(user_id,record_key,day_key,conversation_key,payload) values
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2000-02-01','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','{"original":"receipt"}');
insert into public.daily_conversations(user_id,record_key,day_key,payload) values
 ('dddddddd-dddd-4ddd-8ddd-dddddddddddd','2000-02-01','2000-02-01','{"dayKey":"2000-02-01","sessions":[]}');
create temp table original_archive_rows(name text primary key, relation oid, fingerprint text);
do $$ declare t text; fingerprint text; columns text; begin
 create schema session_legacy_archive_test;
 revoke all on schema session_legacy_archive_test from public,anon,authenticated;
 foreach t in array array['conversations','transcript_fragments','journal_contributions','daily_conversations'] loop
  execute format('select md5(coalesce(jsonb_agg(to_jsonb(r) order by user_id,record_key)::text,''[]'')) from public.%I r',t) into fingerprint;
  insert into original_archive_rows values(t,format('public.%I',t)::regclass::oid,fingerprint);
  select string_agg(format('NULL::%s AS %I',format_type(atttypid,atttypmod),attname),', ' order by attnum)
   into columns from pg_attribute where attrelid=format('public.%I',t)::regclass and attnum>0 and not attisdropped;
  execute format('alter table public.%I set schema session_legacy_archive_test',t);
  execute format('revoke all on session_legacy_archive_test.%I from public,anon,authenticated',t);
  -- No FROM archive: an invoker needs no archive privilege, and cannot remove a false filter.
  execute format('create view public.%I with(security_invoker=true) as select %s where false',t,columns);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
 end loop;
end $$;
revoke all on function public.checkpoint_daily_conversation(jsonb,bigint) from public,anon,authenticated;
revoke all on function public.refresh_daily_conversation(date) from public,anon,authenticated;
revoke all on function public.reconcile_daily_conversation_sources(jsonb,bigint,bigint) from public,anon,authenticated;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","role":"authenticated"}',true);
do $$ declare s jsonb; sid text:='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'; batch jsonb; begin
 if exists(select 1 from public.conversations) or exists(select 1 from public.transcript_fragments) or
    exists(select 1 from public.journal_contributions) or exists(select 1 from public.daily_conversations) then
  raise exception 'Archive exposed through compatibility views'; end if;
 begin perform count(*) from session_legacy_archive_test.conversations;raise exception 'Archive accessible';
 exception when insufficient_privilege then null;end;
 begin perform public.refresh_daily_conversation('2000-02-01');raise exception 'Legacy refresh enabled';
 exception when insufficient_privilege then null;end;
 begin perform public.checkpoint_daily_conversation('{}',0);raise exception 'Legacy checkpoint enabled';
 exception when insufficient_privilege then null;end;
 begin perform public.sync_journal_records('[{"table":"conversations","record_key":"new-old","day_key":"2000-02-01","payload":{},"expected_revision":0}]');
  raise exception 'Old writer enabled';exception when insufficient_privilege or feature_not_supported then null;end;
 s:=jsonb_build_object('schemaVersion',3,'conversationID',sid,'dayKey','2000-02-02','timeZone','America/New_York','startedAt',20,'endedAt',30,'state','ended','revision',1,
 'turns',jsonb_build_array(jsonb_build_object('id',sid||':turn:one','speaker','user','text','Again. Again.','receivedAt',20,'interrupted',false,
 'completion','session_closed','boundary','speaker_change_inferred','interruptionStatus','none_observed','heard','unverified')),
 'playback',jsonb_build_object('playedFrames',0,'queuedFrames',0,'stopped',false,'interrupted',false));
 perform public.checkpoint_session_conversation(s,0);
 perform public.checkpoint_session_conversation(s,0);
 batch:=jsonb_build_array(
 jsonb_build_object('table','journal_entries','record_key','2000-02-02','day_key','2000-02-02','expected_revision',0,'payload',jsonb_build_object('dayKey','2000-02-02','journal','Again. Again.')),
 jsonb_build_object('table','session_contributions','record_key',sid,'conversation_key',sid,'day_key','2000-02-02','expected_revision',0,
 'payload',jsonb_build_object('conversationID',sid,'dayKey','2000-02-02','createdAt',30,'userWords','Again. Again.','sections','e30=')),
 jsonb_build_object('table','daily_findings','record_key','2000-02-02','day_key','2000-02-02','expected_revision',0,'payload','{"health":"","wealth":"","mood":"","time":""}'::jsonb));
 perform public.sync_journal_records(batch);perform public.sync_journal_records(batch);
 if (select count(*) from public.session_conversations)<>1 or (select count(*) from public.session_contributions)<>1 or
  (select count(*) from public.daily_findings)<>1 then raise exception 'Modern source/receipt/finding replay failed'; end if;
 perform set_config('request.jwt.claims','{"sub":"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee","role":"authenticated"}',true);
 if exists(select 1 from public.session_conversations) or exists(select 1 from public.session_contributions) or exists(select 1 from public.journal_entries) then raise exception 'Cross owner leak';end if;
 begin perform public.checkpoint_session_conversation(s,0);raise exception 'Nonowner write';exception when insufficient_privilege then null;end;
end $$;
reset role;
do $$ declare r record; fingerprint text; begin
 for r in select * from original_archive_rows loop
  if format('session_legacy_archive_test.%I',r.name)::regclass::oid<>r.relation then raise exception 'Archive OID changed';end if;
  execute format('select md5(coalesce(jsonb_agg(to_jsonb(t) order by user_id,record_key)::text,''[]'')) from session_legacy_archive_test.%I t',r.name) into fingerprint;
  if fingerprint<>r.fingerprint then raise exception 'Archive bytes changed';end if;
 end loop;
 -- Old receipt still has both real FKs; new receipt points to compact source.
 if (select count(*) from pg_constraint where conrelid='session_legacy_archive_test.journal_contributions'::regclass and contype='f' and confrelid in
  ('session_legacy_archive_test.conversations'::regclass,'public.journal_entries'::regclass))<>2 then raise exception 'Archive FK broken';end if;
 if not exists(select 1 from pg_constraint where conrelid='public.session_contributions'::regclass and contype='f' and confrelid='public.session_conversations'::regclass) then raise exception 'Modern FK broken';end if;
end $$;
-- Full transaction rollback restores schema, ACLs, rows and relation names together.
rollback;
do $$ begin
 if to_regnamespace('session_legacy_archive_test') is not null or
  (select relkind from pg_class where oid='public.conversations'::regclass)<>'r' or
  not has_function_privilege('authenticated','public.refresh_daily_conversation(date)','EXECUTE') then raise exception 'Rollback incomplete';end if;
end $$;
select 'passed: reversible archive OIDs/FKs/fingerprints, empty compatible reads, denied old writer, modern sessions/journal/findings/receipts, replay/owner isolation; rolled back' as verification;
