-- Diagnostic only: reproduces a cutover blocker, NOT a passing acceptance test.
-- All records are synthetic and rolled back. Convert to a positive test when fixed.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('55555555-5555-4555-8555-555555555555','session-owner@example.invalid',now());
insert into journal_private.owner_emails values ('session-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}',true);
do $$
declare sid text:='77777777-7777-4777-8777-777777777777'; s jsonb; batch jsonb; constraint_name text;
begin
 s:=jsonb_build_object('schemaVersion',3,'conversationID',sid,'dayKey','2000-01-01','timeZone','America/New_York',
  'startedAt',20,'endedAt',30,'state','ended','revision',1,
  'turns',jsonb_build_array(jsonb_build_object('id',sid||':user','speaker','user','text','Synthetic user detail.',
   'receivedAt',20,'interrupted',false,'completion','session_closed','boundary','speaker_change_inferred',
   'interruptionStatus','none_observed','heard','unverified')),
  'playback',jsonb_build_object('playedFrames',0,'queuedFrames',0,'stopped',true,'interrupted',false));
 perform public.checkpoint_session_conversation(s,0);
 if not exists(select 1 from public.session_conversations where record_key=lower(sid)) or
    exists(select 1 from public.conversations where record_key=sid) then raise exception 'Diagnostic setup incorrect'; end if;
 batch:=jsonb_build_array(
  jsonb_build_object('table','journal_entries','record_key','2000-01-01','day_key','2000-01-01','expected_revision',0,
   'payload',jsonb_build_object('dayKey','2000-01-01','journal','Synthetic user detail.')),
  jsonb_build_object('table','journal_contributions','record_key',sid,'conversation_key',sid,'day_key','2000-01-01','expected_revision',0,
   'payload',jsonb_build_object('conversationID',sid,'dayKey','2000-01-01','createdAt',30,'userWords','Synthetic user detail.',
    'sections',encode(convert_to('{"journal":{"value":"Synthetic user detail.","evidence":"Synthetic user detail."},"sourceKind":"transcriptFragments"}','UTF8'),'base64'))));
 begin
  perform public.sync_journal_records(batch);
  raise exception 'Expected legacy-parent defect was not reproduced; reassess this diagnostic';
 exception when foreign_key_violation then
  get stacked diagnostics constraint_name=CONSTRAINT_NAME;
  if constraint_name<>'journal_contributions_user_id_conversation_key_fkey' then raise exception 'Unexpected constraint: %',constraint_name; end if;
 end;
 if exists(select 1 from public.journal_entries where day_key='2000-01-01') then raise exception 'Failed batch was not atomic'; end if;
end $$;
rollback;
select 'CONFIRMED BLOCKER: compact session exists, but receipt requires legacy conversations row; journal+receipt batch rolls back with 23503' as diagnostic;
