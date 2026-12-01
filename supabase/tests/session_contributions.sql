-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
-- Synthetic-only positive acceptance for the compact-session organization route.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('55555555-5555-4555-8555-555555555555','receipt-owner@example.invalid',now()),
 ('66666666-6666-4666-8666-666666666666','receipt-other@example.invalid',null);
insert into journal_private.owner_emails values ('receipt-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}',true);
do $$
declare s jsonb; batch jsonb; a jsonb; alias jsonb; sid text:='AAA77777-7777-4777-8777-777777777777';
begin
 if has_table_privilege('authenticated','public.session_contributions','DELETE,TRUNCATE,TRIGGER,REFERENCES') or
    has_table_privilege('anon','public.session_contributions','SELECT,INSERT,UPDATE,DELETE,TRUNCATE') then raise exception 'Excess receipt grants'; end if;
 s:=jsonb_build_object('schemaVersion',3,'conversationID',sid,'dayKey','2000-01-01','timeZone','America/New_York','startedAt',20,'state','capturing','revision',1,
 'turns',jsonb_build_array(jsonb_build_object('id',sid||':user','speaker','user','text','Again. Again.','receivedAt',20,'interrupted',false,
 'completion','provisional','boundary','speaker_change_inferred','interruptionStatus','none_observed','heard','unverified')),
 'playback',jsonb_build_object('playedFrames',0,'queuedFrames',0,'stopped',false,'interrupted',false));
 batch:=jsonb_build_array(jsonb_build_object('table','journal_entries','record_key','2000-01-01','day_key','2000-01-01','expected_revision',0,
 'payload',jsonb_build_object('dayKey','2000-01-01','journal','Again. Again.')),
 jsonb_build_object('table','session_contributions','record_key',sid,'conversation_key',sid,'day_key','2000-01-01','expected_revision',0,
 'payload',jsonb_build_object('conversationID',sid,'dayKey','2000-01-01','createdAt',30,'userWords','Again. Again.','sections','e30=')));
 -- Missing source rejects the receipt atomically, but a journal-only batch can back up independently.
 begin perform public.sync_journal_records(batch);raise exception 'Orphan accepted';exception when foreign_key_violation then null;end;
 if exists(select 1 from public.journal_entries) then raise exception 'Failed receipt batch partially committed'; end if;
 perform public.sync_journal_records(jsonb_build_array(batch->0));
 perform public.checkpoint_session_conversation(s,0);
 begin perform public.sync_journal_records(jsonb_build_array(batch->1));raise exception 'Open source accepted';exception when foreign_key_violation then null;end;
 s:=jsonb_set(s||'{"state":"ended","endedAt":30,"revision":2}','{turns,0,completion}','"session_closed"');
 perform public.checkpoint_session_conversation(s,1);
 a:=public.sync_journal_records(batch);
 if a<>public.sync_journal_records(batch) then raise exception 'Lost receipt replay differs'; end if;
 if (select count(*) from public.session_contributions)<>1 or
    (select source_revision from public.session_contributions)<>2 then raise exception 'Receipt/source revision mismatch'; end if;
 if exists(select 1 from public.conversations) or exists(select 1 from public.transcript_fragments) or exists(select 1 from public.journal_contributions) then raise exception 'Legacy route used'; end if;
 -- A different UUID spelling must not create a second completion for this session.
 alias := (batch->1)||jsonb_build_object('record_key',lower(sid),'conversation_key',lower(sid),
  'payload',(batch->1->'payload')||jsonb_build_object('conversationID',lower(sid)));
 begin
  perform public.sync_journal_records(jsonb_build_array(alias));
  raise exception 'Same-session alias accepted';
 exception when unique_violation then null;end;
 -- The same constraint applies to direct REST inserts, not just the serialized RPC.
 begin
  insert into public.session_contributions(user_id,record_key,day_key,conversation_key,payload)
   values(auth.uid(),lower(sid),'2000-01-01',lower(sid),alias->'payload');
  raise exception 'Direct same-session alias accepted';
 exception when unique_violation then null;end;
 if (select count(*) from public.session_contributions)<>1 or a<>public.sync_journal_records(batch) then
  raise exception 'Rejected alias changed original receipt/replay';end if;
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(batch->1,'{payload,userWords}','"stale edit"')));
  raise exception 'Stale receipt update accepted';exception when serialization_failure then null;end;
 begin
  update public.session_contributions set day_key='2000-01-02';raise exception 'Wrong parent day accepted';
 exception when foreign_key_violation or check_violation then null;end;
 perform set_config('request.jwt.claims','{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated"}',true);
 if exists(select 1 from public.session_contributions) then raise exception 'Nonowner can read receipt'; end if;
 begin perform public.sync_journal_records(batch);raise exception 'Nonowner can write';exception when insufficient_privilege then null;end;
end $$;
reset role;
set local role anon;
do $$ begin
 begin perform count(*) from public.session_contributions;raise exception 'Anonymous receipt read';exception when insufficient_privilege then null;end;
end $$;
reset role;
rollback;
select 'passed: direct session FK, journal-only while pending/open, exact source revision, lost ack, stale conflict, owner/anon, no legacy rows; rolled back' as verification;
