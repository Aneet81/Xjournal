-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('77777777-7777-4777-8777-777777777777','transcript-owner@example.invalid',now()),
 ('88888888-8888-4888-8888-888888888888','transcript-other@example.invalid',null);
insert into journal_private.owner_emails values ('transcript-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}',true);
do $$
declare sid text:='99999999-9999-4999-8999-999999999999'; p jsonb; ack jsonb; body text; receipt jsonb;
begin
 body:='User: '||repeat('I tried. 静かな朝 🙂 ',8000)||E'\nAssistant: How was it?';
 p:=jsonb_build_object('schemaVersion',4,'conversationID',sid,'revision',1,'dayKey','2026-11-08','startedAt',100,'state','capturing','transcript',body);
 ack:=public.checkpoint_session_conversation(p,0);
 if ack->>'conversationID'<>sid or ack->>'revision'<>'1' then raise exception 'Wrong session receipt'; end if;
 perform public.checkpoint_session_conversation(p,0);
 if (select count(*) from public.session_conversations)<>1 then raise exception 'Retry duplicated session'; end if;
 if (select payload->>'transcript' from public.session_conversations where record_key=sid)<>body then raise exception 'Transcript changed'; end if;
 if exists(select 1 from public.transcript_fragments) or exists(select 1 from public.daily_conversations) then raise exception 'Legacy raw rows created'; end if;
 p:=p||jsonb_build_object('revision',2,'state','interrupted','endedAt',200);
 perform public.checkpoint_session_conversation(p,1);
 p:=p||jsonb_build_object('revision',3,'transcript',body||E'\nI tried. I tried.','recoveryStartUTF8',octet_length(body)+1);
 perform public.checkpoint_session_conversation(p,2);
 perform public.checkpoint_session_conversation(p,2);
 begin
  perform public.validate_session_document(p||jsonb_build_object('recoveryStartUTF8',1));
  raise exception 'Invalid recovery separator accepted';
 exception when check_violation then null; end;
 if (select payload->>'transcript' from public.session_conversations where record_key=sid)<>body||E'\nI tried. I tried.' then raise exception 'Recovery changed'; end if;
 begin
  perform public.checkpoint_session_conversation(p||jsonb_build_object('revision',4,'transcript','Changed source'),3);
  raise exception 'Closed source replaced';
 exception when check_violation then null; end;
 begin
  perform public.checkpoint_session_conversation(p||jsonb_build_object('revision',4),1);
  raise exception 'Stale revision accepted';
 exception when serialization_failure then null; end;
 perform public.sync_journal_records(jsonb_build_array(jsonb_build_object('table','journal_entries','record_key','2026-11-08','day_key','2026-11-08','expected_revision',0,'payload',jsonb_build_object('dayKey','2026-11-08','journal','Synthetic journal.'))));
 receipt:=jsonb_build_object('table','session_contributions','record_key',sid,'conversation_key',sid,'day_key','2026-11-08','expected_revision',0,
  'payload',jsonb_build_object('conversationID',sid,'dayKey','2026-11-08','createdAt',210,'sections','e30=','userWords','','sourceRevision',2));
 begin
  perform public.sync_journal_records(jsonb_build_array(receipt));
  raise exception 'Stale organization result accepted';
 exception when check_violation then null; end;
 receipt:=jsonb_set(receipt,'{payload,sourceRevision}','3');
 perform public.sync_journal_records(jsonb_build_array(receipt));
 perform public.sync_journal_records(jsonb_build_array(receipt));
 if (select source_revision from public.session_contributions where record_key=sid)<>3 then raise exception 'Incorrect receipt revision'; end if;
 begin
  perform public.checkpoint_session_conversation(p||jsonb_build_object('revision',4,'transcript',(p->>'transcript')||' Later.'),3);
  raise exception 'Organized source changed';
 exception when check_violation then null; end;
 p:=jsonb_build_object('schemaVersion',4,'conversationID','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','revision',1,'dayKey','2026-11-08','startedAt',300,'state','ended','endedAt',400,'transcript','User: Another session.');
 perform public.checkpoint_session_conversation(p,0);
 if (select count(*) from public.session_conversations)<>2 then raise exception 'Second session missing'; end if;
 perform set_config('request.jwt.claims','{"sub":"88888888-8888-4888-8888-888888888888","role":"authenticated"}',true);
 if exists(select 1 from public.session_conversations) then raise exception 'Cross-owner read'; end if;
 begin perform public.checkpoint_session_conversation(p,0); raise exception 'Cross-owner write'; exception when insufficient_privilege then null; end;
end $$;
rollback;
select 'passed: full >100k Unicode transcript, same-ID/revision receipt, exact replay, two sessions, recovery append, stale/closed overwrite rejection, owner isolation, no legacy raw rows' as verification;
