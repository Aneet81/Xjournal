-- Only synthetic fixtures; suitable for an isolated test database. No archive migration.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('55555555-5555-4555-8555-555555555555','turn-owner@example.invalid',now()),
 ('66666666-6666-4666-8666-666666666666','turn-other@example.invalid',now());
insert into journal_private.owner_emails values ('turn-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}',true);
do $$
declare s jsonb; t jsonb; a jsonb; retry jsonb; saved jsonb; first_session jsonb; receipt jsonb; before_payload jsonb;
begin
 -- An existing legacy session must remain byte-for-byte unchanged and in position.
 insert into public.daily_conversations(user_id,record_key,day_key,payload) values(auth.uid(),'2000-01-01','2000-01-01',
 '{"dayKey":"2000-01-01","sessions":[{"conversationID":"legacy","startedAt":10,"turns":[{"speaker":"user","text":"Existing original."}]}]}');
 first_session:=(select payload#>'{sessions,0}' from public.daily_conversations where day_key='2000-01-01');
 t:=jsonb_build_object('id','turn-one','sessionID','77777777-7777-4777-8777-777777777777','speaker','user','text','Very very good.',
 'startMS',0,'endMS',12000,'sourceEventIDs',jsonb_build_array('one'),'interrupted',false,'heard','unverified','completion','provisional');
 s:=jsonb_build_object('schemaVersion',2,'conversationID','77777777-7777-4777-8777-777777777777','dayKey','2000-01-01','timeZone','America/New_York',
 'startedAt',20,'state','capturing','revision',1,'turns',jsonb_build_array(t),'sourceHashes',jsonb_build_object('one',repeat('a',64)),'playback','{}'::jsonb);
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
 perform public.checkpoint_daily_conversation(s,1);
 saved:=(select payload from public.daily_conversations where day_key='2000-01-01');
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
 perform public.checkpoint_daily_conversation(s,0);
 if (select jsonb_array_length(payload->'sessions') from public.daily_conversations where day_key='2000-01-01')<>3 then raise exception 'Session missing/duplicated'; end if;
 if (select payload#>'{sessions,0}' from public.daily_conversations where day_key='2000-01-01')<>first_session then raise exception 'Prior legacy session replaced'; end if;
 before_payload:=(select payload from public.daily_conversations where day_key='2000-01-01');
 -- Legacy refresher must not discard turn-based sessions, even when it has no raw parents for them.
 perform public.refresh_daily_conversation('2000-01-01');
 if (select payload from public.daily_conversations where day_key='2000-01-01')<>before_payload then raise exception 'Legacy refresh erased staged session'; end if;
 begin
  perform public.checkpoint_daily_conversation(jsonb_set(jsonb_set(s,'{conversationID}','"99999999-9999-4999-8999-999999999999"'),'{startedAt}','15'),0);
  raise exception 'Out-of-order offline session rearranged earlier sessions';
 exception when serialization_failure then null; end;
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
 perform public.sync_journal_records('[{"table":"conversations","record_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","day_key":"2000-01-02","expected_revision":0,"payload":{"startedAt":40,"nextSequence":1,"closeConfirmed":true}},{"table":"transcript_fragments","record_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:piece","conversation_key":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","expected_revision":0,"payload":{"speaker":"user","text":"Original.","sequence":0,"startMS":0,"endMS":100}}]');
 t:=jsonb_build_object('id','new-turn','sessionID','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','speaker','user','text','Original.',
 'sourceEventIDs',jsonb_build_array('piece'),'interrupted',false,'heard','unverified');
 s:=jsonb_build_object('schemaVersion',2,'conversationID','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','dayKey','2000-01-02','timeZone','America/New_York',
 'startedAt',40,'state','capturing','revision',1,'turns',jsonb_build_array(t),'sourceHashes',jsonb_build_object('piece',repeat('c',64)),'playback','{}'::jsonb);
 perform public.checkpoint_daily_conversation(s,0);
 before_payload:=(select payload from public.daily_conversations where day_key='2000-01-02');
 perform public.refresh_daily_conversation('2000-01-02');
 if (select payload from public.daily_conversations where day_key='2000-01-02')<>before_payload then raise exception 'Legacy same-session refresh erased new format'; end if;
 if (select payload->>'text' from public.transcript_fragments where record_key='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:piece')<>'Original.' then raise exception 'Original fragment altered'; end if;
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
select 'passed: daily append, stable turns, exact replay, stale/overlap rejection, immutable closed sessions, legacy coexistence, rollback and owner isolation' as verification;
