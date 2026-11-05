-- Only synthetic fixtures; suitable for an isolated test database. No archive migration.
begin;
create function pg_temp.attach_turn_proofs(s jsonb) returns jsonb language plpgsql as $$
declare t jsonb; event text; raw text; pieces jsonb:='{}'; hashes jsonb:='{}'; sequence integer:=0;
begin
 for t in select value from jsonb_array_elements(s->'turns') loop
  if jsonb_array_length(t->'sourceEventIDs')<>1 then raise exception 'Use explicit source fixtures for multi-piece turns'; end if;
  for event in select value from jsonb_array_elements_text(t->'sourceEventIDs') loop
   raw:=jsonb_strip_nulls(jsonb_build_object('id',event,'speaker',t->>'speaker','text',t->>'text',
    'sequence',sequence,'receivedAt',0,'startMS',t->'startMS','endMS',t->'endMS'))::text;
   pieces:=pieces||jsonb_build_object(event,raw);
   hashes:=hashes||jsonb_build_object(event,encode(sha256(convert_to(raw,'UTF8')),'hex'));
   sequence:=sequence+1;
  end loop;
 end loop;
 return s||jsonb_build_object('sourcePieces',pieces,'sourceHashes',hashes);
end $$;
insert into auth.users(id,email,email_confirmed_at) values
 ('55555555-5555-4555-8555-555555555555','turn-owner@example.invalid',now()),
 ('66666666-6666-4666-8666-666666666666','turn-other@example.invalid',now());
insert into journal_private.owner_emails values ('turn-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}',true);
do $$
declare s jsonb; t jsonb; a jsonb; retry jsonb; saved jsonb; first_session jsonb; receipt jsonb; before_payload jsonb; attack jsonb;
begin
 -- An existing legacy session must remain byte-for-byte unchanged and in position.
 insert into public.daily_conversations(user_id,record_key,day_key,payload) values(auth.uid(),'2000-01-01','2000-01-01',
 '{"dayKey":"2000-01-01","sessions":[{"conversationID":"legacy","startedAt":10,"turns":[{"speaker":"user","text":"Existing original."}]}]}');
 first_session:=(select payload#>'{sessions,0}' from public.daily_conversations where day_key='2000-01-01');
 t:=jsonb_build_object('id','turn-one','sessionID','77777777-7777-4777-8777-777777777777','speaker','user','text','Very very good.',
 'startMS',0,'endMS',12000,'sourceEventIDs',jsonb_build_array('one'),'interrupted',false,'heard','unverified','completion','provisional');
 s:=jsonb_build_object('schemaVersion',2,'conversationID','77777777-7777-4777-8777-777777777777','dayKey','2000-01-01','timeZone','America/New_York',
 'startedAt',20,'state','capturing','revision',1,'turns',jsonb_build_array(t),'sourceHashes',jsonb_build_object('one',repeat('a',64)),'playback','{}'::jsonb);
 s:=pg_temp.attach_turn_proofs(s);
 a:=public.checkpoint_daily_conversation(s,0);
 retry:=public.checkpoint_daily_conversation(s,0);
 if a<>retry then raise exception 'Replay changed receipt'; end if;
 if (select payload#>'{sessions,0}' from public.daily_conversations where day_key='2000-01-01')<>first_session then raise exception 'Earlier session changed'; end if;
 -- Append a different speaker while retaining all received words/identities.
 t:=jsonb_build_object('id','turn-two','sessionID',s->>'conversationID','speaker','assistant','text','All received agent words.',
 'startMS',13000,'endMS',14000,'sourceEventIDs',jsonb_build_array('two'),'interrupted',true,'heard','unverified','completion','interrupted');
 s:=jsonb_set(s,'{turns}',(s->'turns')||jsonb_build_array(t));
 s:=jsonb_set(s,'{sourceHashes}',(s->'sourceHashes')||jsonb_build_object('two',repeat('b',64)));
 s:=jsonb_set(s,'{revision}','2');
 s:=pg_temp.attach_turn_proofs(s);
 perform public.checkpoint_daily_conversation(s,1);
 saved:=(select payload from public.daily_conversations where day_key='2000-01-01');
 -- New events must not open a hole for changing earlier wording or speaker.
 attack:=jsonb_set(s,'{turns}',(s->'turns')||jsonb_build_array(jsonb_build_object(
  'id','turn-three','sessionID',s->>'conversationID','speaker','user','text','New words.',
  'sourceEventIDs',jsonb_build_array('three'),'interrupted',false,'heard','unverified')));
 attack:=pg_temp.attach_turn_proofs(jsonb_set(attack,'{revision}','3'));
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(attack,'{turns,0,text}','"Rewritten earlier words."'),2);
  raise exception 'Earlier wording changed while a new event was added';
 exception when check_violation then null; end;
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(attack,'{turns,0,speaker}','"assistant"'),2);
  raise exception 'Earlier speaker changed while a new event was added';
 exception when check_violation then null; end;
 begin
  perform public.checkpoint_daily_conversation(pg_temp.attach_turn_proofs(jsonb_set(attack,'{turns,0,text}','"Rehashed replacement."')),2);
  raise exception 'Rehashed original source replacement accepted';
 exception when check_violation then null; end;

 begin
  perform public.checkpoint_daily_conversation(jsonb_set(s,'{revision}','3'),1);
  raise exception 'Stale overlapping save accepted';
 exception when serialization_failure then null; end;
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(jsonb_set(s,'{sourceHashes}','{}'),'{revision}','3'),2);
  raise exception 'Missing source identities accepted';
 exception when raise_exception then
  if sqlerrm='Missing source identities accepted' then raise; end if;
 end;
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(jsonb_set(s,'{turns,0,text}','"rewritten"'),'{revision}','3'),2);
  raise exception 'Wording changed without new captions';
 exception when check_violation then null; end;
 -- Late fragments can split/reorder provisional runs, but cannot remove a stable existing turn ID.
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(jsonb_set(s,'{turns}',jsonb_build_array(t)),'{revision}','3'),2);
  raise exception 'Earlier turn removed';
 exception when raise_exception then
  if sqlerrm='Earlier turn removed' then raise; end if;
 end;
 -- Ended session is immutable. Received assistant text remains even though playback was interrupted.
 s:=jsonb_set(jsonb_set(s,'{state}','"interrupted"'),'{revision}','3');
 perform public.checkpoint_daily_conversation(s,2);
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(s,'{revision}','4'),3);
  raise exception 'Closed session changed';
 exception when check_violation then null; end;
 -- Another session on the same day appends, without moving the earlier two sessions.
 s:=jsonb_build_object('schemaVersion',2,'conversationID','88888888-8888-4888-8888-888888888888','dayKey','2000-01-01','timeZone','America/New_York',
 'startedAt',30,'state','capturing','revision',1,'turns','[]'::jsonb,'sourceHashes','{}'::jsonb,'playback','{}'::jsonb);
 s:=pg_temp.attach_turn_proofs(s);
 perform public.checkpoint_daily_conversation(s,0);
 if (select jsonb_array_length(payload->'sessions') from public.daily_conversations where day_key='2000-01-01')<>3 then raise exception 'Session missing/duplicated'; end if;
 if (select payload#>'{sessions,0}' from public.daily_conversations where day_key='2000-01-01')<>first_session then raise exception 'Prior legacy session replaced'; end if;
 before_payload:=(select payload from public.daily_conversations where day_key='2000-01-01');
 -- Legacy refresher must not discard turn-based sessions, even when it has no raw parents for them.
 perform public.refresh_daily_conversation('2000-01-01');
 if (select payload from public.daily_conversations where day_key='2000-01-01')<>before_payload then raise exception 'Legacy refresh erased staged session'; end if;
 -- A failed earlier upload can arrive after a later successful one, without rewriting existing sessions.
 attack:=jsonb_set(jsonb_set(s,'{conversationID}','"99999999-9999-4999-8999-999999999999"'),'{startedAt}','15');
 perform public.checkpoint_daily_conversation(attack,0);
 perform public.checkpoint_daily_conversation(attack,0);
 if (select jsonb_agg(x.value order by x.n) from public.daily_conversations d,
   lateral jsonb_array_elements(d.payload->'sessions') with ordinality x(value,n)
   where day_key='2000-01-01' and x.value->>'conversationID'<>attack->>'conversationID')<>before_payload->'sessions'
 then raise exception 'Earlier retry changed existing payloads/order'; end if;
 if (select payload#>>'{sessions,1,conversationID}' from public.daily_conversations where day_key='2000-01-01')<>attack->>'conversationID'
 then raise exception 'Earlier retry not inserted chronologically'; end if;
 before_payload:=(select payload from public.daily_conversations where day_key='2000-01-01');
 perform public.refresh_daily_conversation('2000-01-01');
 if (select payload from public.daily_conversations where day_key='2000-01-01')<>before_payload then raise exception 'Legacy refresh reordered earlier retry'; end if;
 -- Equal timestamps insert after existing peers, without changing their relative order.
 attack:=jsonb_set(attack,'{conversationID}','"dddddddd-dddd-4ddd-8ddd-dddddddddddd"');
 perform public.checkpoint_daily_conversation(attack,0);
 if (select payload#>>'{sessions,2,conversationID}' from public.daily_conversations where day_key='2000-01-01')<>attack->>'conversationID'
 then raise exception 'Equal-start insertion moved existing peer'; end if;
 before_payload:=(select payload from public.daily_conversations where day_key='2000-01-01');
 begin
  perform public.checkpoint_daily_conversation(s-'schemaVersion',0); raise exception 'Missing required field accepted';
 exception when raise_exception then if sqlerrm='Missing required field accepted' then raise; end if; end;
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(s,'{dayKey}','"2000-01-02"'),0);
  raise exception 'Session duplicated under another day';
 exception when check_violation then null; end;
 -- Exceptions never leave a partial daily update behind.
 if (select payload from public.daily_conversations where day_key='2000-01-01')<>before_payload then raise exception 'Failed request partially committed'; end if;
 -- Staging can coexist when LEGACY upload wins the race for the same newly recorded session.
 perform public.sync_journal_records('[{"table":"conversations","record_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","day_key":"2000-01-02","expected_revision":0,"payload":{"startedAt":40,"nextSequence":1,"closeConfirmed":true}},{"table":"transcript_fragments","record_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:piece","conversation_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","expected_revision":0,"payload":{"speaker":"user","text":"Original.","sequence":0,"startMS":0,"endMS":100,"receivedAt":0}}]');
 t:=jsonb_build_object('id','new-turn','sessionID','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','speaker','user','text','Original.',
 'sourceEventIDs',jsonb_build_array('piece'),'startMS',0,'endMS',100,'interrupted',false,'heard','unverified');
 s:=jsonb_build_object('schemaVersion',2,'conversationID','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','dayKey','2000-01-02','timeZone','America/New_York',
 'startedAt',40,'state','capturing','revision',1,'turns',jsonb_build_array(t),'sourceHashes',jsonb_build_object('piece',repeat('c',64)),'playback','{}'::jsonb);
 s:=pg_temp.attach_turn_proofs(s);
 perform public.checkpoint_daily_conversation(s,0);
 before_payload:=(select payload from public.daily_conversations where day_key='2000-01-02');
 perform public.refresh_daily_conversation('2000-01-02');
 if (select payload from public.daily_conversations where day_key='2000-01-02')<>before_payload then raise exception 'Legacy same-session refresh erased new format'; end if;
 if (select payload->>'text' from public.transcript_fragments where record_key='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:piece')<>'Original.' then raise exception 'Original fragment altered'; end if;
 -- A legacy-only writer after promotion cannot erase the authoritative v2 checkpoint.
 -- Its additional evidence remains in originals for explicit reconciliation; this is not automatic merging.
 perform public.sync_journal_records('[{"table":"transcript_fragments","record_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:late-legacy","conversation_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","expected_revision":0,"payload":{"speaker":"assistant","text":"Late legacy evidence.","sequence":1,"startMS":200,"endMS":300,"receivedAt":1}}]');
 if (select payload from public.daily_conversations where day_key='2000-01-02')<>before_payload then raise exception 'Late legacy writer replaced authoritative checkpoint'; end if;
 if not exists(select 1 from public.transcript_fragments where record_key='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:late-legacy' and payload->>'text'='Late legacy evidence.') then
  raise exception 'Late legacy evidence lost';
 end if;

end $$;
-- Explicit raw source pieces, not reconstructed whole-turn text.
create function pg_temp.with_sources(s jsonb, sources jsonb) returns jsonb language sql as $$
 select s||jsonb_build_object('sourcePieces',coalesce(jsonb_object_agg(p->>'id',p::text),'{}'),
  'sourceHashes',coalesce(jsonb_object_agg(p->>'id',encode(sha256(convert_to(p::text,'UTF8')),'hex')),'{}'))
 from jsonb_array_elements(sources) p;
$$;
do $$
declare s jsonb; pieces jsonb; late jsonb; attack jsonb; old_proofs jsonb; receipt jsonb; bad jsonb;
begin
 s:='{"schemaVersion":2,"conversationID":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","dayKey":"2000-01-03","timeZone":"UTC","startedAt":50,"state":"capturing","revision":1,"playback":{},"turns":[{"id":"user-a","sessionID":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","speaker":"user","text":"Very very good.","sourceEventIDs":["a","c"],"startMS":0,"endMS":30,"interrupted":false,"heard":"unverified"}]}';
 pieces:='[{"id":"a","speaker":"user","text":"Very ","sequence":0,"receivedAt":1,"startMS":0,"endMS":5},{"id":"c","speaker":"user","text":"very good.","sequence":1,"receivedAt":2,"startMS":20,"endMS":30}]';
 s:=pg_temp.with_sources(s,pieces);
 perform public.checkpoint_daily_conversation(s,0);
 old_proofs:=s->'sourcePieces';
 -- A late assistant caption splits the prior user run; the first stable user ID survives.
 pieces:=pieces||'[{"id":"b","speaker":"assistant","text":"Yes.","sequence":2,"receivedAt":3,"startMS":10,"endMS":15}]'::jsonb;
 late:=jsonb_set(jsonb_set(s,'{revision}','2'),'{turns}', '[{"id":"user-a","sessionID":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","speaker":"user","text":"Very ","sourceEventIDs":["a"],"startMS":0,"endMS":5,"interrupted":false,"heard":"unverified"},{"id":"assistant-b","sessionID":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","speaker":"assistant","text":"Yes.","sourceEventIDs":["b"],"startMS":10,"endMS":15,"interrupted":false,"heard":"unverified"},{"id":"user-c","sessionID":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","speaker":"user","text":"very good.","sourceEventIDs":["c"],"startMS":20,"endMS":30,"interrupted":false,"heard":"unverified"}]');
 late:=pg_temp.with_sources(late,pieces);
 if late->'sourcePieces'->'a'<>old_proofs->'a' or late->'sourcePieces'->'c'<>old_proofs->'c' then raise exception 'Fixture changed old proofs'; end if;
 receipt:=public.checkpoint_daily_conversation(late,1);
 if public.checkpoint_daily_conversation(late,1)<>receipt then raise exception 'Regrouped replay changed receipt'; end if;
 -- UUID spelling variants must share identity and cannot bypass owner/day pinning or rename a session.
 attack:=replace(late::text,'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB')::jsonb;
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(attack,'{dayKey}','"2000-01-05"'),0);
  raise exception 'UUID case variant bypassed pinned date';
 exception when check_violation then null; end;
 begin
  perform public.checkpoint_daily_conversation(attack,1);
  raise exception 'UUID case variant renamed an existing session';
 exception when check_violation then null; end;
 begin
  perform public.checkpoint_daily_conversation(replace(late::text,'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','bbbbbbbbbbbb4bbb8bbbbbbbbbbbbbbb')::jsonb,0);
  raise exception 'Nonstandard UUID spelling accepted';
 exception when check_violation then null; end;

 begin
  perform public.checkpoint_daily_conversation(jsonb_set(jsonb_set(late,'{revision}','3'),'{turns,0,endMS}','6'),2);
  raise exception 'Invented turn timing accepted';
 exception when check_violation then null; end;
 -- Proof sequences must be nonnegative integers, unique and contiguous; rehashing is not authority.
 foreach bad in array array['-1'::jsonb,'0.5'::jsonb,'1'::jsonb,'4'::jsonb] loop
  attack:=pg_temp.with_sources(jsonb_set(late,'{revision}','3'),jsonb_set(pieces,'{0,sequence}',bad));
  begin
   perform public.checkpoint_daily_conversation(attack,2);
   raise exception 'Invalid sequence accepted';
  exception when check_violation then null; end;
 end loop;
 -- Mixed missing timestamps follow native coalesce(startMS,sequence), preserving unknown bounds.
 s:=jsonb_set(jsonb_set(s,'{conversationID}','"cccccccc-cccc-4ccc-8ccc-cccccccccccc"'),'{dayKey}','"2000-01-04"');
 s:=jsonb_set(s,'{turns}','[{"id":"mixed","sessionID":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","speaker":"user","text":"Unknown. Timed.","sourceEventIDs":["unknown","timed"],"startMS":100,"endMS":120,"interrupted":false,"heard":"unverified"}]');
 pieces:='[{"id":"timed","speaker":"user","text":"Timed.","sequence":0,"receivedAt":1,"startMS":100,"endMS":120},{"id":"unknown","speaker":"user","text":"Unknown. ","sequence":1,"receivedAt":2}]';
 s:=pg_temp.with_sources(s,pieces);
 perform public.checkpoint_daily_conversation(s,0);
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(jsonb_set(s,'{revision}','2'),'{turns,0,sourceEventIDs}','["timed","unknown"]'),1);
  raise exception 'Wrong mixed timestamp order accepted';
 exception when check_violation then null; end;
end $$;
select set_config('request.jwt.claims','{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated"}',true);
do $$ begin
 if exists(select 1 from public.daily_conversations) then raise exception 'Nonowner read'; end if;
 begin perform public.checkpoint_daily_conversation('{}',0); raise exception 'Nonowner write'; exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
 begin perform public.checkpoint_daily_conversation('{}',0); raise exception 'Anonymous write'; exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
select 'passed: chronological offline insertion/ties, stable multi-piece regrouping/replay, sequence/timing/order proofs, UUID identity spelling, stale rejection, immutable closed sessions, legacy coexistence, rollback and owner isolation' as verification;
