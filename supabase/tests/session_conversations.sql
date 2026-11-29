-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
begin;
do $$ begin
 if exists(select 1 from (values('DELETE'),('TRUNCATE'),('TRIGGER'),('REFERENCES')) p(priv)
    where has_table_privilege('authenticated','public.session_conversations',p.priv)) or
    has_table_privilege('anon','public.session_conversations','SELECT,INSERT,UPDATE,DELETE,TRUNCATE') then
  raise exception 'Session client privileges exceed SELECT/INSERT/UPDATE';
 end if;
end $$;
create function pg_temp.native_shape(s jsonb) returns jsonb language plpgsql as $$
declare t jsonb; turns jsonb:='[]'; sid text:=s->>'conversationID';
begin
 for t in select value from jsonb_array_elements(s->'turns') loop
  t:=jsonb_build_object('receivedAt',0,'completion','provisional','changedAtRevision',1,
    'boundary','speaker_change_inferred','interruptionStatus','none_observed')||t;
  if left(t->>'id',length(sid)+1)<>sid||':' then t:=jsonb_set(t,'{id}',to_jsonb(sid||':'||(t->>'id'))); end if;
  turns:=turns||jsonb_build_array(t);
 end loop;
 return s||jsonb_build_object('turns',turns,'playback',jsonb_build_object('playedFrames',0,'queuedFrames',0,'stopped',false,'interrupted',false)||coalesce(s->'playback','{}'));
end $$;
create function pg_temp.attach_turn_proofs(s jsonb) returns jsonb language plpgsql as $$
declare t jsonb; event text; raw text; pieces jsonb:='{}'; hashes jsonb:='{}'; sequence integer:=0;
begin
 s:=pg_temp.native_shape(s);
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
 ('55555555-5555-4555-8555-555555555555','session-owner@example.invalid',now()),
 ('66666666-6666-4666-8666-666666666666','session-other@example.invalid',null);
insert into journal_private.owner_emails values ('session-owner@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}',true);
do $$
declare s jsonb; saved jsonb; t jsonb; a jsonb; legacy jsonb; compact jsonb; before_daily jsonb;
begin
 t:=jsonb_build_object('id','one','sessionID','77777777-7777-4777-8777-777777777777','speaker','user','text',repeat('Natural repetition. ',4000),
 'startMS',0,'endMS',12000,'sourceEventIDs',jsonb_build_array('one'),'interrupted',false,'heard','unverified');
 s:=pg_temp.attach_turn_proofs(jsonb_build_object('schemaVersion',2,'conversationID','77777777-7777-4777-8777-777777777777',
 'dayKey','2000-01-01','timeZone','America/New_York','startedAt',20,'state','capturing','revision',1,'turns',jsonb_build_array(t),'playback','{}'::jsonb));
 legacy:=s;
 select (s-array['sourcePieces','sourceHashes'])||jsonb_build_object('schemaVersion',3,'turns',jsonb_agg(x-array['sessionID','sourceEventIDs','changedAtRevision'])) into s from jsonb_array_elements(s->'turns') x;
 a:=public.checkpoint_session_conversation(s,0);
 if a<>public.checkpoint_session_conversation(s,0) then raise exception 'Lost acknowledgement replay failed'; end if;
 if (select count(*) from public.session_conversations)<>1 then raise exception 'Not one session row'; end if;
 if exists(select 1 from public.session_conversations where payload ? 'sourcePieces' or payload ? 'sourceHashes') then raise exception 'Duplicate piece collection'; end if;
 if exists(select 1 from public.transcript_fragments) or exists(select 1 from public.daily_conversations) then raise exception 'Checkpoint wrote fragments/daily row'; end if;
 begin
  perform public.checkpoint_session_conversation(s||'{"revision":2,"state":"ended","endedAt":40}',1);
  raise exception 'Provisional turns marked complete';
 exception when check_violation then null; end;
 saved:=s;
 s:=s||jsonb_build_object('revision',2,'state','interrupted','recoveryObservedAt',30);
 perform public.checkpoint_session_conversation(s,1);
 if (select payload from public.session_conversations)<>s then raise exception 'Exact readback failed'; end if;
 begin
  perform public.checkpoint_session_conversation(saved,0);
  raise exception 'Stale client accepted';
 exception when serialization_failure then null; end;
 begin
  perform public.checkpoint_session_conversation(s||'{"revision":3,"state":"ended"}',2);
  raise exception 'Closed checkpoint mutated';
 exception when check_violation then null; end;
 begin
  update public.session_conversations set payload=payload||jsonb_build_object('sourcePieces',jsonb_build_object('one','changed')),revision=3;
  raise exception 'Direct REST corruption accepted';
 exception when check_violation then null; end;
 -- Previous daily-v2 lost receipt materializes one compact row without changing the old row.
 legacy:=replace(legacy::text,'77777777-7777-4777-8777-777777777777','88888888-8888-4888-8888-888888888888')::jsonb;
 legacy:=legacy||jsonb_build_object('state','interrupted','revision',11,'recoveryObservedAt',30);
 insert into public.daily_conversations(user_id,record_key,day_key,payload) values(auth.uid(),'2000-01-01','2000-01-01',jsonb_build_object('dayKey','2000-01-01','sessions',jsonb_build_array(legacy)));
 before_daily:=(select payload from public.daily_conversations where day_key='2000-01-01');
 select (legacy-array['sourcePieces','sourceHashes'])||jsonb_build_object('schemaVersion',3,'turns',jsonb_agg(x-array['sessionID','sourceEventIDs','changedAtRevision'])) into compact from jsonb_array_elements(legacy->'turns') x;
 perform public.checkpoint_session_conversation(compact,11);
 perform public.checkpoint_session_conversation(compact,11); -- lost bridge acknowledgement is idempotent
 compact:=jsonb_build_object('schemaVersion',4,'conversationID',compact->>'conversationID','dayKey',compact->>'dayKey',
  'startedAt',compact->'startedAt','state','interrupted','revision',12,'transcript','User: '||(compact->'turns'->0->>'text'));
 perform public.checkpoint_session_conversation(compact,11);
 perform public.checkpoint_session_conversation(compact,11); -- lost final acknowledgement is also idempotent
 if (select payload from public.session_conversations where record_key='88888888-8888-4888-8888-888888888888')<>compact then raise exception 'Legacy-to-full transcript promotion changed payload'; end if;
 if (select payload from public.daily_conversations where day_key='2000-01-01')<>before_daily then raise exception 'Old history changed'; end if;
 if (select count(*) from public.session_conversations)<>2 then raise exception 'Legacy replay not materialized once'; end if;
 perform set_config('request.jwt.claims','{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated"}',true);
 if exists(select 1 from public.session_conversations) then raise exception 'Cross owner read'; end if;
 begin
  perform public.checkpoint_session_conversation(s,2);
  raise exception 'Cross owner write';
 exception when insufficient_privilege then null; end;
end $$;
rollback;
