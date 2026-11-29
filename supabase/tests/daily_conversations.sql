-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
-- Synthetic data only; always roll back. Run after owner_isolation.sql, not inside it.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('33333333-3333-4333-8333-333333333333','daily-owner-test@example.invalid',now()),
 ('44444444-4444-4444-8444-444444444444','daily-other-test@example.invalid',null);
insert into journal_private.owner_emails values ('daily-owner-test@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"33333333-3333-4333-8333-333333333333","role":"authenticated"}',true);
do $$
declare batch jsonb; answer jsonb; prior_revision bigint; prior_count integer; prior_payload jsonb;
begin
 perform public.sync_journal_records('[
 {"table":"conversations","record_key":"later","day_key":"2000-01-01","expected_revision":0,"payload":{"id":"later","startedAt":200,"nextSequence":0,"closeConfirmed":true}},
 {"table":"conversations","record_key":"earlier","day_key":"2000-01-01","expected_revision":0,"payload":{"id":"earlier","startedAt":100,"nextSequence":3,"closeConfirmed":true}}
 ]');
 batch:='[
 {"table":"transcript_fragments","record_key":"a","conversation_key":"earlier","expected_revision":0,"payload":{"sequence":0,"startMS":10,"speaker":"user","text":"Hello "}},
 {"table":"transcript_fragments","record_key":"b","conversation_key":"earlier","expected_revision":0,"payload":{"sequence":1,"startMS":20,"speaker":"assistant","text":"Hi."}}
 ]';
 perform public.sync_journal_records(batch);
 select payload,revision into answer,prior_revision from public.daily_conversations where day_key='2000-01-01';
 if answer#>>'{sessions,0,conversationID}'<>'earlier' or (answer#>>'{sessions,0,captureComplete}')::boolean then raise exception 'Chronology or partial coverage wrong'; end if;
 perform public.sync_journal_records(batch);
 if (select revision from public.daily_conversations where day_key='2000-01-01')<>prior_revision then raise exception 'Identical retry changed daily record'; end if;
 perform public.sync_journal_records('[{"table":"transcript_fragments","record_key":"c","conversation_key":"earlier","expected_revision":0,"payload":{"sequence":2,"startMS":11,"speaker":"user","text":"world"}}]');
 select payload into answer from public.daily_conversations where day_key='2000-01-01';
 if answer#>>'{sessions,0,turns,0,text}'<>'Hello world' or answer#>>'{sessions,0,turns,1,text}'<>'Hi.'
 or not (answer#>>'{sessions,0,captureComplete}')::boolean then raise exception 'Complete dialogue or speaker attribution wrong'; end if;
 if (select count(*) from public.daily_conversations)<>1 then raise exception 'More than one row for day'; end if;
 prior_payload:=answer;
 begin
  perform public.sync_journal_records('[{"table":"transcript_fragments","record_key":"a","conversation_key":"earlier","expected_revision":1,"payload":{"sequence":0,"speaker":"user","text":"overwrite"}}]');
  raise exception 'Original dialogue overwritten';
 exception when check_violation then null; end;
 begin
  perform public.sync_journal_records('[{"table":"conversations","record_key":"earlier","day_key":"2000-01-02","expected_revision":1,"payload":{"id":"earlier","startedAt":100,"nextSequence":3,"closeConfirmed":true}}]');
  raise exception 'Session date moved';
 exception when check_violation then null; end;
 select count(*) into prior_count from public.transcript_fragments;
 begin
  perform public.sync_journal_records('[
   {"table":"transcript_fragments","record_key":"rollback","conversation_key":"earlier","expected_revision":0,"payload":{"sequence":3,"speaker":"user","text":"Must roll back"}},
   {"table":"transcript_fragments","record_key":"orphan","conversation_key":"missing","expected_revision":0,"payload":{"sequence":0,"speaker":"user","text":"orphan"}}
  ]');
  raise exception 'Partial batch committed';
 exception when foreign_key_violation then null; end;
 if (select count(*) from public.transcript_fragments)<>prior_count or (select payload from public.daily_conversations where day_key='2000-01-01')<>prior_payload then raise exception 'Atomic rollback failed'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}',true);
do $$ begin
 if exists(select 1 from public.daily_conversations) then raise exception 'Nonowner read allowed'; end if;
 begin
  perform public.refresh_daily_conversation('2000-01-01'); raise exception 'Nonowner refresh allowed';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
 begin
  perform count(*) from public.daily_conversations; raise exception 'Anonymous read allowed';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
select 'passed: session/turn chronology, both speakers, partial/completed coverage, retry, single daily row, immutable words/date, atomic rollback, owner isolation; synthetic data rolled back' as verification;
