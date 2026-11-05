-- Explicit reconciliation only. No historical rewrite or automatic activation.
-- The normal checkpoint RPC retains closed-session immutability.
create or replace function public.validate_daily_turn_checkpoint_shape(session_payload jsonb, expected_revision bigint) returns void
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); sid text; day date; rev bigint; turn jsonb; hashes jsonb;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if expected_revision is null or not (session_payload ?& array['schemaVersion','conversationID','dayKey','timeZone','startedAt','state','revision','turns','sourceHashes','playback']) or jsonb_typeof(session_payload) is distinct from 'object' or session_payload->>'schemaVersion' is distinct from '2'
 or jsonb_typeof(session_payload->'turns') is distinct from 'array' or jsonb_typeof(session_payload->'sourceHashes') is distinct from 'object'
 or jsonb_typeof(session_payload->'startedAt') is distinct from 'number' or jsonb_typeof(session_payload->'revision') is distinct from 'number'
 or session_payload->>'state' is null or session_payload->>'state' not in ('capturing','ended','interrupted') or expected_revision<0 then raise exception 'Invalid checkpoint'; end if;
 -- Accept only the native decoder's required numeric-date/Int64 and enum contract.
 if jsonb_typeof(session_payload->'schemaVersion') is distinct from 'number' or
    jsonb_typeof(session_payload->'conversationID') is distinct from 'string' or
    jsonb_typeof(session_payload->'dayKey') is distinct from 'string' or
    jsonb_typeof(session_payload->'timeZone') is distinct from 'string' or
    not exists(select 1 from pg_timezone_names where name=session_payload->>'timeZone') and session_payload->>'timeZone'<>'legacy_unrecorded' or
    session_payload->>'timeZone'='' or
    abs((session_payload->>'startedAt')::numeric)>1.7976931348623157e308 or
    exists(select 1 from jsonb_each(session_payload) f where f.key in ('endedAt','recoveryObservedAt') and
      (jsonb_typeof(f.value) not in ('number','null') or jsonb_typeof(f.value)='number' and abs((f.value::text)::numeric)>1.7976931348623157e308)) or
    session_payload->'integrityWarning' is not null and session_payload->'integrityWarning'<>'null'::jsonb or
    jsonb_typeof(session_payload->'playback') is distinct from 'object' or
    not ((session_payload->'playback') ?& array['playedFrames','queuedFrames','stopped','interrupted']) then
  raise exception 'Unreadable native session metadata' using errcode='23514';
 end if;
 if exists(select 1 from jsonb_each(session_payload->'playback') f where
    f.key in ('playedFrames','queuedFrames') and (jsonb_typeof(f.value) is distinct from 'number' or
      (f.value::text)::numeric<0 or (f.value::text)::numeric>9223372036854775807 or trunc((f.value::text)::numeric)<>(f.value::text)::numeric) or
    f.key in ('stopped','interrupted') and jsonb_typeof(f.value) is distinct from 'boolean') then
  raise exception 'Unreadable native playback metadata' using errcode='23514';
 end if;
 sid:=session_payload->>'conversationID';
 -- UUID parsing alone accepts alternate spellings; require one standard shape and serialize its logical identity.
 if sid is null or sid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
  raise exception 'Invalid session identity spelling' using errcode='23514';
 end if;
 perform sid::uuid;
 day:=(session_payload->>'dayKey')::date;
 if sid is null or day is null or day::text<>session_payload->>'dayKey' then raise exception 'Invalid session/day'; end if;
 if (session_payload->>'revision')::numeric>9223372036854775807 then raise exception 'Invalid checkpoint revision' using errcode='23514'; end if;
 rev:=(session_payload->>'revision')::bigint;
 if rev<=0 or rev::numeric<>(session_payload->>'revision')::numeric then raise exception 'Invalid checkpoint revision'; end if;
 hashes:=session_payload->'sourceHashes';
 if exists(select 1 from jsonb_each(hashes) h where jsonb_typeof(h.value) is distinct from 'string') then
  raise exception 'Caption hashes must be JSON strings' using errcode='23514';
 end if;
 if exists(select 1 from jsonb_each_text(hashes) h where h.key='' or h.value is null or h.value !~ '^[a-f0-9]{64}$') then raise exception 'Invalid caption identity'; end if;
 for turn in select value from jsonb_array_elements(session_payload->'turns') loop
  if turn->>'speaker' is null or not (turn ?& array['id','sessionID','speaker','text','sourceEventIDs','interrupted','heard']) or turn->>'speaker' not in ('user','assistant') or turn->>'id' is null or turn->>'id'=''
   or turn->>'sessionID' is distinct from sid or jsonb_typeof(turn->'text') is distinct from 'string'
   or jsonb_typeof(turn->'sourceEventIDs') is distinct from 'array'
   or jsonb_typeof(turn->'interrupted') is distinct from 'boolean'
   or turn->>'heard' is distinct from 'unverified' then raise exception 'Invalid turn'; end if;
  if exists(select 1 from jsonb_array_elements(turn->'sourceEventIDs') e where jsonb_typeof(e.value) is distinct from 'string') then
   raise exception 'Source event IDs must be JSON strings' using errcode='23514';
  end if;
  if not (turn ?& array['receivedAt','completion','changedAtRevision','boundary','interruptionStatus']) or
     jsonb_typeof(turn->'receivedAt') is distinct from 'number' or abs((turn->>'receivedAt')::numeric)>1.7976931348623157e308 or
     jsonb_typeof(turn->'changedAtRevision') is distinct from 'number' or
     (turn->>'changedAtRevision')::numeric<0 or (turn->>'changedAtRevision')::numeric>rev or
     trunc((turn->>'changedAtRevision')::numeric)<>(turn->>'changedAtRevision')::numeric or
     turn->>'completion' is null or turn->>'completion' not in ('provisional','session_closed','interrupted','uncertain_after_interruption') or
     turn->>'boundary' is null or turn->>'boundary' not in ('speaker_change_inferred','overlap_inferred') or
     turn->>'interruptionStatus' is null or turn->>'interruptionStatus' not in ('none_observed','output_stopped_with_audio_queued','possible_session_interruption') or
     left(lower(turn->>'id'),length(sid)+1)<>lower(sid)||':' then
   raise exception 'Unreadable native turn metadata' using errcode='23514';
  end if;
 end loop;
 if (select count(*) from jsonb_array_elements(session_payload->'turns'))<>(select count(distinct t->>'id') from jsonb_array_elements(session_payload->'turns') t)
 then raise exception 'Duplicate turn'; end if;
 if (select count(*) from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e)
  <> (select count(distinct e.value) from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e)
 or (select count(*) from jsonb_object_keys(hashes))<>(select count(*) from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e)
 or exists(select 1 from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e where not hashes ? e.value)
 then raise exception 'Missing or repeated caption identity'; end if;
end $$;
revoke all on function public.validate_daily_turn_checkpoint_shape(jsonb,bigint) from public,anon;
grant execute on function public.validate_daily_turn_checkpoint_shape(jsonb,bigint) to authenticated;

create or replace function public.checkpoint_daily_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); day date; sid text; current_document jsonb; sessions jsonb; prior jsonb;
 rev bigint; position integer; turn jsonb; old_turn jsonb; hashes jsonb; event text;
begin
 perform public.validate_daily_turn_checkpoint_shape(session_payload,expected_revision);
 sid:=session_payload->>'conversationID'; day:=(session_payload->>'dayKey')::date;
 rev:=(session_payload->>'revision')::bigint; hashes:=session_payload->'sourceHashes';
 -- Session identity cannot be replayed under another date, including simultaneous requests.
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'turn_session'||(sid::uuid)::text,0));
 if exists(select 1 from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->'sessions') x
  where d.user_id=uid and d.day_key<>day and lower(x->>'conversationID')=lower(sid)) then
  raise exception 'Session is already pinned to another date' using errcode='23514';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'daily_conversations'||day::text,0));
 select payload into current_document from public.daily_conversations where user_id=uid and day_key=day for update;
 sessions:=coalesce(current_document->'sessions','[]');
 select value,ordinality::integer-1 into prior,position from jsonb_array_elements(sessions) with ordinality where lower(value->>'conversationID')=lower(sid);
 if prior is not null and prior->>'conversationID' is distinct from sid then
  raise exception 'Existing session identity spelling cannot change' using errcode='23514';
 end if;
 -- A remotely reconciled checkpoint must make an old outbox visibly stale before proof comparison.
 if prior->>'schemaVersion'='2' and prior is distinct from session_payload and
    ((prior->>'revision')::bigint<>expected_revision or rev<=expected_revision) then
  raise exception 'Stale checkpoint; phone copy retained' using errcode='40001';
 end if;
 perform public.validate_daily_turn_sources(session_payload,prior);
 if prior->>'schemaVersion'='2' then
  -- Lost acknowledgements replay identically, even when their expected revision is older.
  if prior=session_payload then return jsonb_build_object('revision',rev); end if;
  if (prior->>'revision')::bigint<>expected_revision or rev<=expected_revision then raise exception 'Stale checkpoint; phone copy retained' using errcode='40001'; end if;
  if prior->>'state'<>'capturing' then raise exception 'Ended session is immutable' using errcode='23514'; end if;
  if prior->'startedAt' is distinct from session_payload->'startedAt' or prior->'dayKey' is distinct from session_payload->'dayKey'
   or prior->'timeZone' is distinct from session_payload->'timeZone' then raise exception 'Session identity changed' using errcode='23514'; end if;
  for event in select jsonb_object_keys(prior->'sourceHashes') loop
   if hashes->event is distinct from prior->'sourceHashes'->event then raise exception 'Original caption identity removed/replaced' using errcode='23514'; end if;
  end loop;
  for old_turn in select value from jsonb_array_elements(prior->'turns') loop
   if not exists(select 1 from jsonb_array_elements(session_payload->'turns') t where t->>'id'=old_turn->>'id') then raise exception 'Original turn removed' using errcode='23514'; end if;
   if hashes=prior->'sourceHashes' and not exists(select 1 from jsonb_array_elements(session_payload->'turns') t where t->>'id'=old_turn->>'id' and t->>'text'=old_turn->>'text') then raise exception 'Original wording replaced' using errcode='23514'; end if;
  end loop;
 else
  if expected_revision<>0 then raise exception 'Unknown checkpoint revision' using errcode='40001'; end if;
  -- During staging legacy upload can arrive first for this NEW session. Require every received identity.
  if prior is not null then
   if prior->'startedAt' is distinct from session_payload->'startedAt' then raise exception 'Legacy identity mismatch' using errcode='23514'; end if;
   for event in select e.value from jsonb_array_elements(prior->'turns') t cross join lateral jsonb_array_elements_text(t->'fragmentIDs') e loop
    if not hashes ? substring(event from length(sid)+2) then raise exception 'Legacy source missing; migration required' using errcode='23514'; end if;
   end loop;
  end if;
 end if;
 if prior is null then
  -- Insert before the first strictly later session. Existing payloads and relative order remain unchanged;
  -- ties append after existing peers. The owner/day lock serializes concurrent insertions.
  select coalesce(min(n) filter(where (s->>'startedAt')::numeric>(session_payload->>'startedAt')::numeric),jsonb_array_length(sessions)+1)
   into position from jsonb_array_elements(sessions) with ordinality x(s,n);
  select jsonb_agg(s order by n) into sessions from (
   select s,n::numeric from jsonb_array_elements(sessions) with ordinality x(s,n)
   union all select session_payload,position::numeric-0.5
  ) ordered;
 else sessions:=jsonb_set(sessions,array[position::text],session_payload); end if;
 insert into public.daily_conversations(user_id,record_key,day_key,payload)
 values(uid,day::text,day,jsonb_build_object('dayKey',day::text,'sessions',sessions))
 on conflict(user_id,record_key) do update set payload=excluded.payload,revision=daily_conversations.revision+1,updated_at=now();
 return jsonb_build_object('revision',rev);
end $$;
revoke all on function public.checkpoint_daily_conversation(jsonb,bigint) from public,anon;
grant execute on function public.checkpoint_daily_conversation(jsonb,bigint) to authenticated;

-- The caller supplies a reviewed candidate plus BOTH observed revisions. This is not an orphan append endpoint.
create or replace function public.reconcile_daily_conversation_sources(session_payload jsonb, expected_revision bigint, expected_legacy_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); sid text; day date; rev bigint; document jsonb; sessions jsonb; prior jsonb;
 position integer; legacy jsonb; legacy_revision bigint; legacy_day date; expected_count bigint; source_count bigint;
 fragment record; piece jsonb; field text; event text;
begin
 perform public.validate_daily_turn_checkpoint_shape(session_payload,expected_revision);
 if expected_legacy_revision is null or expected_legacy_revision<=0 then
  raise exception 'Observed legacy revision required' using errcode='23514';
 end if;
 sid:=session_payload->>'conversationID'; day:=(session_payload->>'dayKey')::date; rev:=(session_payload->>'revision')::bigint;
 -- Match the old writer's lock order. Parent FOR UPDATE also blocks FK inserts from direct legacy writers.
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'voice_sync',0));
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'turn_session'||(sid::uuid)::text,0));
 select c.payload,c.revision,c.day_key into legacy,legacy_revision,legacy_day from public.conversations c
  where c.user_id=uid and c.record_key=sid for update;
 if legacy is null or legacy_day is distinct from day or legacy->>'id' is distinct from sid or
    legacy->'startedAt' is distinct from session_payload->'startedAt' or
    not (legacy ?& array['date','startedAt','state','closeConfirmed','applied','isJournalSession','nextSequence','durationSeconds']) or
    jsonb_typeof(legacy->'date') is distinct from 'number' or abs((legacy->>'date')::numeric)>1.7976931348623157e308 or
    jsonb_typeof(legacy->'state') is distinct from 'string' or legacy->>'state'='' or
    jsonb_typeof(legacy->'closeConfirmed') is distinct from 'boolean' or jsonb_typeof(legacy->'applied') is distinct from 'boolean' or
    legacy->'isJournalSession' is distinct from 'true'::jsonb or
    exists(select 1 from jsonb_each(legacy) f where f.key='endedAt' and
      (jsonb_typeof(f.value) not in ('number','null') or jsonb_typeof(f.value)='number' and abs((f.value::text)::numeric)>1.7976931348623157e308)) or
    exists(select 1 from jsonb_each(legacy) f where f.key in ('failure','remoteID','recoveredUserWords') and jsonb_typeof(f.value) not in ('string','null')) or
    jsonb_typeof(legacy->'durationSeconds') is distinct from 'number' or (legacy->>'durationSeconds')::numeric<0 or
    (legacy->>'durationSeconds')::numeric>1.7976931348623157e308 or
    jsonb_typeof(legacy->'nextSequence') is distinct from 'number' or
    (legacy->>'nextSequence')::numeric<0 or (legacy->>'nextSequence')::numeric>9223372036854775807 or
    trunc((legacy->>'nextSequence')::numeric)<>(legacy->>'nextSequence')::numeric then
  raise exception 'Complete matching original session metadata required' using errcode='23514';
 end if;
 expected_count:=(legacy->>'nextSequence')::bigint;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'daily_conversations'||day::text,0));
 if exists(select 1 from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->'sessions') x
  where d.user_id=uid and d.day_key<>day and lower(x->>'conversationID')=lower(sid)) then
  raise exception 'Session is already pinned to another date' using errcode='23514';
 end if;
 select payload into document from public.daily_conversations where user_id=uid and day_key=day for update;
 sessions:=document->'sessions';
 select value,ordinality::integer-1 into prior,position from jsonb_array_elements(sessions) with ordinality
  where lower(value->>'conversationID')=lower(sid);
 if prior->>'schemaVersion' is distinct from '2' or prior->>'conversationID' is distinct from sid or
    prior->>'state' not in ('ended','interrupted') then
  raise exception 'Explicit reconciliation requires an existing closed v2 checkpoint' using errcode='23514';
 end if;
 if prior is distinct from session_payload and
    ((prior->>'revision')::bigint<>expected_revision or rev<=expected_revision or legacy_revision<>expected_legacy_revision) then
  raise exception 'Reconciliation snapshot changed; reload both copies' using errcode='40001';
 end if;
 -- Preserve every session metadata key, including unknown recovery metadata; only derived turns/proofs/revision may differ.
 if (prior-array['turns','sourcePieces','sourceHashes','revision']) is distinct from
    (session_payload-array['turns','sourcePieces','sourceHashes','revision']) then
  raise exception 'Original session metadata cannot change during reconciliation' using errcode='23514';
 end if;
 perform public.validate_daily_turn_checkpoint_shape(prior,0);
 perform public.validate_daily_turn_sources(prior,null);
 perform public.validate_daily_turn_sources(session_payload,null);
 if jsonb_typeof(prior->'sourcePieces') is distinct from 'object' or jsonb_typeof(prior->'sourceHashes') is distinct from 'object' then
  raise exception 'Prior checkpoint lacks exact recoverable source proofs' using errcode='23514';
 end if;
 for event in select jsonb_object_keys(prior->'sourcePieces') loop
  if session_payload->'sourcePieces'->event is distinct from prior->'sourcePieces'->event or
     session_payload->'sourceHashes'->event is distinct from prior->'sourceHashes'->event then
   raise exception 'Original caption proof cannot be changed or removed' using errcode='23514';
  end if;
 end loop;
 select count(*) into source_count from public.transcript_fragments where user_id=uid and conversation_key=sid;
 if source_count<>expected_count or source_count<>(select count(*) from jsonb_object_keys(session_payload->'sourcePieces')) then
  raise exception 'Candidate must exactly cover the complete original sequence' using errcode='23514';
 end if;
 for fragment in select record_key,payload from public.transcript_fragments where user_id=uid and conversation_key=sid loop
  if left(fragment.record_key,length(sid)+1)<>sid||':' or fragment.payload->>'id' is distinct from fragment.record_key or
     fragment.payload->>'conversationID' is distinct from sid then
   raise exception 'Original fragment identity is incomplete or inconsistent' using errcode='23514';
  end if;
  event:=substring(fragment.record_key from length(sid)+2);
  piece:=(session_payload->'sourcePieces'->>event)::jsonb;
  if piece is null or piece->>'id' is distinct from event then
   raise exception 'Original fragment missing from reconciliation candidate' using errcode='23514';
  end if;
  foreach field in array array['speaker','text','sequence','startMS','endMS','receivedAt'] loop
   if coalesce(fragment.payload->field,'null'::jsonb) is distinct from coalesce(piece->field,'null'::jsonb) then
    raise exception 'Reconciliation source differs from stored legacy fragment' using errcode='23514';
   end if;
  end loop;
 end loop;
 -- A retry can observe a later metadata revision without rewriting anything, but only after exact current source coverage is verified.
 if prior=session_payload then return jsonb_build_object('revision',rev); end if;
 if (prior->>'revision')::bigint<>expected_revision or rev<=expected_revision or legacy_revision<>expected_legacy_revision then
  raise exception 'Reconciliation snapshot changed; reload both copies' using errcode='40001';
 end if;
 if (select count(*) from jsonb_object_keys(prior->'sourcePieces'))>=source_count then
  raise exception 'Reconciliation requires additional stored legacy evidence' using errcode='23514';
 end if;
 sessions:=jsonb_set(sessions,array[position::text],session_payload);
 update public.daily_conversations set payload=jsonb_set(document,'{sessions}',sessions),revision=revision+1,updated_at=now()
  where user_id=uid and day_key=day;
 return jsonb_build_object('revision',rev);
end $$;
revoke all on function public.reconcile_daily_conversation_sources(jsonb,bigint,bigint) from public,anon;
grant execute on function public.reconcile_daily_conversation_sources(jsonb,bigint,bigint) to authenticated;
