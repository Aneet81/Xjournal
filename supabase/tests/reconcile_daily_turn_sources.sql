-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
-- Synthetic-only explicit reconciliation tests; every fixture is rolled back.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('33333333-3333-4333-8333-333333333333','reconciliation-owner@example.invalid',now()),
 ('44444444-4444-4444-8444-444444444444','reconciliation-other@example.invalid',null);
insert into journal_private.owner_emails values('reconciliation-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"33333333-3333-4333-8333-333333333333","role":"authenticated"}',true);
create function pg_temp.rehash(s jsonb,event text,piece jsonb) returns jsonb language sql as $$
 select jsonb_set(jsonb_set(s,array['sourcePieces',event],to_jsonb(piece::text)),array['sourceHashes',event],to_jsonb(encode(sha256(convert_to(piece::text,'UTF8')),'hex')))
$$;
do $$
declare original jsonb:='{"state": "ended", "turns": [{"id": "ABCDEF01-0000-4000-8000-000000000002:a", "text": "First. Second.", "endMS": 30, "heard": "unverified", "speaker": "user", "startMS": 0, "boundary": "speaker_change_inferred", "sessionID": "ABCDEF01-0000-4000-8000-000000000002", "completion": "session_closed", "receivedAt": -30628799.875, "interrupted": false, "sourceEventIDs": ["a", "c"], "changedAtRevision": 1, "interruptionStatus": "none_observed"}], "dayKey": "2000-01-12", "playback": {"stopped": false, "interrupted": false, "playedFrames": 0, "queuedFrames": 0}, "revision": 1, "timeZone": "UTC", "startedAt": -30628800, "sourceHashes": {"a": "fb65c9e98b3467cfc122fb04752185f92d9893999c3903022ec283a41cba3f64", "c": "d87f8ea47625976dc4a638b06c195166e2d5296671b4cb149d6496cf331d0751"}, "sourcePieces": {"a": "{\"id\": \"a\", \"text\": \"First. \", \"endMS\": 5, \"speaker\": \"user\", \"startMS\": 0, \"sequence\": 0, \"receivedAt\": -30628799.875000}", "c": "{\"id\": \"c\", \"text\": \"Second.\", \"endMS\": 30, \"speaker\": \"user\", \"startMS\": 20, \"sequence\": 1, \"receivedAt\": -30628798.875000}"}, "schemaVersion": 2, "conversationID": "ABCDEF01-0000-4000-8000-000000000002", "endedAt": -30628790}'::jsonb; candidate jsonb:='{"state": "ended", "turns": [{"id": "ABCDEF01-0000-4000-8000-000000000002:regrouped-a", "text": "First. ", "endMS": 5, "heard": "unverified", "speaker": "user", "startMS": 0, "boundary": "speaker_change_inferred", "sessionID": "ABCDEF01-0000-4000-8000-000000000002", "completion": "session_closed", "receivedAt": -30628799.875, "interrupted": false, "sourceEventIDs": ["a"], "changedAtRevision": 2, "interruptionStatus": "none_observed"}, {"id": "ABCDEF01-0000-4000-8000-000000000002:b", "text": "Okay.", "endMS": 15, "heard": "unverified", "speaker": "assistant", "startMS": 10, "boundary": "speaker_change_inferred", "sessionID": "ABCDEF01-0000-4000-8000-000000000002", "completion": "session_closed", "receivedAt": -30628797.875, "interrupted": false, "sourceEventIDs": ["b"], "changedAtRevision": 2, "interruptionStatus": "none_observed"}, {"id": "ABCDEF01-0000-4000-8000-000000000002:c", "text": "Second.", "endMS": 30, "heard": "unverified", "speaker": "user", "startMS": 20, "boundary": "speaker_change_inferred", "sessionID": "ABCDEF01-0000-4000-8000-000000000002", "completion": "session_closed", "receivedAt": -30628798.875, "interrupted": false, "sourceEventIDs": ["c"], "changedAtRevision": 2, "interruptionStatus": "none_observed"}], "dayKey": "2000-01-12", "playback": {"stopped": false, "interrupted": false, "playedFrames": 0, "queuedFrames": 0}, "revision": 2, "timeZone": "UTC", "startedAt": -30628800, "sourceHashes": {"a": "fb65c9e98b3467cfc122fb04752185f92d9893999c3903022ec283a41cba3f64", "b": "ba13ae530ebdcd09b09f325967b0dba9484d90140ef51895a83020eaa71ebcc8", "c": "d87f8ea47625976dc4a638b06c195166e2d5296671b4cb149d6496cf331d0751"}, "sourcePieces": {"a": "{\"id\": \"a\", \"text\": \"First. \", \"endMS\": 5, \"speaker\": \"user\", \"startMS\": 0, \"sequence\": 0, \"receivedAt\": -30628799.875000}", "b": "{\"id\": \"b\", \"text\": \"Okay.\", \"endMS\": 15, \"speaker\": \"assistant\", \"startMS\": 10, \"sequence\": 2, \"receivedAt\": -30628797.875000}", "c": "{\"id\": \"c\", \"text\": \"Second.\", \"endMS\": 30, \"speaker\": \"user\", \"startMS\": 20, \"sequence\": 1, \"receivedAt\": -30628798.875000}"}, "schemaVersion": 2, "conversationID": "ABCDEF01-0000-4000-8000-000000000002", "endedAt": -30628790}'::jsonb; legacy_records jsonb:='[{"table": "conversations", "record_key": "ABCDEF01-0000-4000-8000-000000000002", "day_key": "2000-01-12", "expected_revision": 0, "payload": {"id": "ABCDEF01-0000-4000-8000-000000000002", "date": -30628800, "state": "captured", "applied": false, "endedAt": -30628790, "startedAt": -30628800, "nextSequence": 3, "closeConfirmed": true, "durationSeconds": 10, "isJournalSession": true}}, {"table": "transcript_fragments", "record_key": "ABCDEF01-0000-4000-8000-000000000002:a", "conversation_key": "ABCDEF01-0000-4000-8000-000000000002", "expected_revision": 0, "payload": {"id": "ABCDEF01-0000-4000-8000-000000000002:a", "text": "First. ", "endMS": 5, "speaker": "user", "startMS": 0, "sequence": 0, "receivedAt": -30628799.875, "conversationID": "ABCDEF01-0000-4000-8000-000000000002"}}, {"table": "transcript_fragments", "record_key": "ABCDEF01-0000-4000-8000-000000000002:b", "conversation_key": "ABCDEF01-0000-4000-8000-000000000002", "expected_revision": 0, "payload": {"id": "ABCDEF01-0000-4000-8000-000000000002:b", "text": "Okay.", "endMS": 15, "speaker": "assistant", "startMS": 10, "sequence": 2, "receivedAt": -30628797.875, "conversationID": "ABCDEF01-0000-4000-8000-000000000002"}}, {"table": "transcript_fragments", "record_key": "ABCDEF01-0000-4000-8000-000000000002:c", "conversation_key": "ABCDEF01-0000-4000-8000-000000000002", "expected_revision": 0, "payload": {"id": "ABCDEF01-0000-4000-8000-000000000002:c", "text": "Second.", "endMS": 30, "speaker": "user", "startMS": 20, "sequence": 1, "receivedAt": -30628798.875, "conversationID": "ABCDEF01-0000-4000-8000-000000000002"}}]'::jsonb;
 sid text:=original->>'conversationID'; day date:=(original->>'dayKey')::date;
 before_sources jsonb; after_sources jsonb; before_day jsonb; receipt jsonb; attack jsonb; piece jsonb; field text; revision_before bigint;
begin
 perform public.checkpoint_daily_conversation(original,0);
 perform public.sync_journal_records(legacy_records);
 select payload into before_day from public.daily_conversations where day_key=day;
 if before_day#>'{sessions,0}'<>original then raise exception 'Fixture did not reproduce v2-first legacy-only gap'; end if;
 -- Invalid optional original metadata/non-journal sources are held; the synthetic edit rolls back with the rejection.
 foreach field in array array['endedAt','failure','remoteID','recoveredUserWords','isJournalSession'] loop
  begin
   update public.conversations set payload=jsonb_set(payload,array[field],case field when 'endedAt' then '"not-a-date"'::jsonb
    when 'isJournalSession' then 'false'::jsonb else '123'::jsonb end) where record_key=sid;
   perform public.reconcile_daily_conversation_sources(candidate,1,1);
   raise exception 'Unreadable original metadata or non-journal session accepted';
  exception when check_violation then null; end;
 end loop;
 -- Ordinary capture cannot silently amend a closed checkpoint.
 begin
  perform public.checkpoint_daily_conversation(candidate,1);
  raise exception 'Normal checkpoint amended closed source';
 exception when check_violation then null; end;
 begin
  perform public.reconcile_daily_conversation_sources(candidate,1,2);
  raise exception 'Stale legacy revision accepted';
 exception when serialization_failure then null; end;
 begin
  perform public.reconcile_daily_conversation_sources(candidate,0,1);
  raise exception 'Stale staged revision accepted';
 exception when serialization_failure then null; end;
 begin
  perform public.reconcile_daily_conversation_sources(jsonb_set(original,'{revision}','2'),1,1);
  raise exception 'Missing legacy event accepted';
 exception when check_violation then null; end;
 foreach field in array array['text','speaker','sequence','startMS','endMS','receivedAt'] loop
  piece:=(candidate->'sourcePieces'->>'b')::jsonb;
  piece:=jsonb_set(piece,array[field],case field when 'text' then '"Changed."'::jsonb when 'speaker' then '"user"'::jsonb else '999'::jsonb end);
  attack:=pg_temp.rehash(candidate,'b',piece);
  if field='text' then attack:=jsonb_set(attack,'{turns,1,text}','"Changed."');
  elsif field='speaker' then
   attack:=jsonb_set(attack,'{turns}',jsonb_build_array(
    jsonb_set(jsonb_set(jsonb_set(candidate#>'{turns,0}','{text}',to_jsonb((candidate#>>'{turns,0,text}')||(candidate#>>'{turns,1,text}')||(candidate#>>'{turns,2,text}'))),'{sourceEventIDs}','["a","b","c"]'),'{endMS}','30')));
  elsif field in ('startMS','endMS') then
   piece:=jsonb_set((candidate->'sourcePieces'->>'b')::jsonb,array[field],case when field='startMS' then '11'::jsonb else '16'::jsonb end);
   attack:=pg_temp.rehash(candidate,'b',piece);attack:=jsonb_set(attack,array['turns','1',field],piece->field);
  end if;
  begin
   perform public.reconcile_daily_conversation_sources(attack,1,1);
   raise exception 'Changed stored legacy source accepted';
  exception when check_violation then
   if field<>'sequence' and sqlerrm<>'Reconciliation source differs from stored legacy fragment' then
    raise exception 'Source % failed before exact legacy comparison: %',field,sqlerrm;
   end if;
  end;
 end loop;
 foreach field in array array['state','startedAt','dayKey','timeZone','endedAt','playback','recoveryObservedAt'] loop
  attack:=jsonb_set(candidate,array[field],case field when 'state' then '"interrupted"'::jsonb when 'dayKey' then '"2000-01-13"'::jsonb
    when 'timeZone' then '"America/New_York"'::jsonb when 'playback' then '{"playedFrames":1,"queuedFrames":0,"stopped":false,"interrupted":false}'::jsonb else '123'::jsonb end);
  begin
   perform public.reconcile_daily_conversation_sources(attack,1,1);
   raise exception 'Changed session metadata accepted';
  exception when check_violation then null; end;
 end loop;
 -- A fabricated event cannot replace a missing SQL event, even with valid hashes/canonical grouping.
 piece:=(candidate->'sourcePieces'->>'b')::jsonb;
 attack:=jsonb_set(jsonb_set(jsonb_set(candidate,'{sourcePieces}',(candidate->'sourcePieces')-'b'),'{sourceHashes}',(candidate->'sourceHashes')-'b'),'{turns,1,sourceEventIDs}','["invented"]');
 attack:=pg_temp.rehash(attack,'invented',jsonb_set(piece,'{id}','"invented"'));
 begin
  perform public.reconcile_daily_conversation_sources(attack,1,1);
  raise exception 'Fabricated orphan event accepted';
 exception when check_violation then
  if sqlerrm<>'Original fragment missing from reconciliation candidate' then raise;end if;
 end;
 -- Prior raw proof replacement fails even if a new hash is supplied.
 piece:=(candidate->'sourcePieces'->>'a')::jsonb;
 attack:=pg_temp.rehash(candidate,'a',jsonb_set(piece,'{receivedAt}','123'));
 begin
  perform public.reconcile_daily_conversation_sources(attack,1,1);
  raise exception 'Prior raw proof changed';
 exception when check_violation then null; end;
 if (select payload from public.daily_conversations where day_key=day)<>before_day then raise exception 'Rejected repair changed daily row'; end if;
 select jsonb_build_object('metadata',(select to_jsonb(c) from public.conversations c where record_key=sid),
  'fragments',(select jsonb_agg(to_jsonb(f) order by record_key) from public.transcript_fragments f where conversation_key=sid)) into before_sources;
 receipt:=public.reconcile_daily_conversation_sources(candidate,1,1);
 if receipt<>jsonb_build_object('revision',2) then raise exception 'Wrong reconciliation receipt'; end if;
 select revision into revision_before from public.daily_conversations where day_key=day;
 if public.reconcile_daily_conversation_sources(candidate,1,1)<>receipt then raise exception 'Lost acknowledgement changed receipt'; end if;
 if (select revision from public.daily_conversations where day_key=day)<>revision_before then raise exception 'Replay rewrote daily row'; end if;
 if (select payload#>'{sessions,0}' from public.daily_conversations where day_key=day)<>candidate then raise exception 'Reconciled payload differs'; end if;
 select jsonb_build_object('metadata',(select to_jsonb(c) from public.conversations c where record_key=sid),
  'fragments',(select jsonb_agg(to_jsonb(f) order by record_key) from public.transcript_fragments f where conversation_key=sid)) into after_sources;
 if before_sources<>after_sources then raise exception 'Reconciliation altered original records'; end if;
 -- An old closed local outbox remains stale and must be surfaced for review, never automatically rewritten.
 begin
  perform public.checkpoint_daily_conversation(original,0);
  raise exception 'Old closed outbox replaced explicit repair';
 exception when serialization_failure then null; end;
 if (select payload#>'{sessions,0}' from public.daily_conversations where day_key=day)<>candidate then raise exception 'Old retry changed repaired source'; end if;
 perform public.refresh_daily_conversation(day);
 if (select payload#>'{sessions,0}' from public.daily_conversations where day_key=day)<>candidate then raise exception 'Legacy refresh erased explicit repair'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}',true);
do $$ begin
 begin perform public.reconcile_daily_conversation_sources('{}',0,1);raise exception 'Nonowner repair accepted';exception when insufficient_privilege then null;end;
end $$;
reset role;set local role anon;
do $$ begin
 begin perform public.reconcile_daily_conversation_sources('{}',0,1);raise exception 'Anon repair accepted';exception when insufficient_privilege then null;end;
end $$;
reset role;rollback;
select 'passed: explicit closed catch-up, both CAS versions, exact sources/metadata, regrouping, lost-ack replay, old-outbox conflict, original preservation and owner isolation' as verification;
