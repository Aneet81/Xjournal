-- Additive integrity repair. No historical rewrite, source deletion or default activation.
-- The exact serialized source piece is hashed and used to reconstruct each turn server-side.
create or replace function public.validate_daily_turn_sources(session_payload jsonb, prior jsonb) returns void
language plpgsql security invoker set search_path='' as $$
declare pieces jsonb:=session_payload->'sourcePieces'; hashes jsonb:=session_payload->'sourceHashes';
 event text; raw text; piece jsonb; turn jsonb; old_turn jsonb; candidate jsonb;
 rebuilt text; same_speaker boolean; original jsonb; field text; sid text:=session_payload->>'conversationID';
 first_ms numeric; last_ms numeric; ordered_ids jsonb; submitted_ids jsonb; previous_speaker text;
begin
 if jsonb_typeof(pieces) is distinct from 'object' or
    (select count(*) from jsonb_object_keys(pieces))<>(select count(*) from jsonb_object_keys(hashes)) then
  raise exception 'Exact caption proofs required' using errcode='23514';
 end if;
 for event,raw in select key,value from jsonb_each_text(pieces) loop
  if jsonb_typeof(pieces->event) is distinct from 'string' or not hashes ? event or
     hashes->>event is distinct from encode(sha256(convert_to(raw,'UTF8')),'hex') then
   raise exception 'Caption proof hash mismatch' using errcode='23514';
  end if;
  piece:=raw::jsonb;
  if not (piece ?& array['id','speaker','text','sequence','receivedAt']) or
     jsonb_typeof(piece->'id') is distinct from 'string' or piece->>'id' is distinct from event or
     (piece->>'speaker' is null or piece->>'speaker' not in ('user','assistant')) or jsonb_typeof(piece->'text') is distinct from 'string' or
     jsonb_typeof(piece->'sequence') is distinct from 'number' or jsonb_typeof(piece->'receivedAt') is distinct from 'number' then
   raise exception 'Invalid exact caption proof' using errcode='23514';
  end if;
  if (piece->>'sequence')::numeric<0 or trunc((piece->>'sequence')::numeric)<>(piece->>'sequence')::numeric or
     exists(select 1 from jsonb_each(piece) f where f.key in ('startMS','endMS') and jsonb_typeof(f.value) not in ('number','null')) or
     exists(select 1 from jsonb_each(piece) f where f.key in ('startMS','endMS') and jsonb_typeof(f.value)='number' and
       ((f.value::text)::numeric<0 or (f.value::text)::numeric>1.7976931348623157e308)) or
     abs((piece->>'receivedAt')::numeric)>1.7976931348623157e308 or
     (piece->>'startMS')::numeric>(piece->>'endMS')::numeric then
   raise exception 'Invalid caption sequence or timing' using errcode='23514';
  end if;
 end loop;
 if (select count(distinct (value::jsonb->>'sequence')::numeric) from jsonb_each_text(pieces))<>(select count(*) from jsonb_each_text(pieces)) or
    exists(select 1 from jsonb_each_text(pieces) where (value::jsonb->>'sequence')::numeric>=(select count(*) from jsonb_each_text(pieces))) then
  raise exception 'Caption sequence must be unique and contiguous from zero' using errcode='23514';
 end if;
 -- Match native ordering exactly: known audio start in milliseconds, otherwise receipt sequence;
 -- native Double comparison (not arbitrary-precision numeric) precedes the integer sequence tie-break.
 -- Missing timestamps stay unknown, never fabricated from receipt order.
 select coalesce(jsonb_agg(key order by coalesce((value::jsonb->>'startMS')::double precision,(value::jsonb->>'sequence')::double precision),
   (value::jsonb->>'sequence')::numeric),'[]') into ordered_ids from jsonb_each_text(pieces);
 select coalesce(jsonb_agg(e.value order by t.n,e.n),'[]') into submitted_ids
 from jsonb_array_elements(session_payload->'turns') with ordinality t(value,n)
 cross join lateral jsonb_array_elements(t.value->'sourceEventIDs') with ordinality e(value,n);
 if ordered_ids is distinct from submitted_ids then
  raise exception 'Turn source order differs from captured timing and receipt sequence' using errcode='23514';
 end if;
 for turn in select value from jsonb_array_elements(session_payload->'turns') loop
  if previous_speaker=turn->>'speaker' then
   raise exception 'Adjacent same-speaker sources must form one maximal turn' using errcode='23514';
  end if;
  previous_speaker:=turn->>'speaker';
  select string_agg((pieces->>e.value)::jsonb->>'text','' order by e.n),
         bool_and(((pieces->>e.value)::jsonb->>'speaker')=turn->>'speaker')
   ,min(((pieces->>e.value)::jsonb->>'startMS')::numeric),max(((pieces->>e.value)::jsonb->>'endMS')::numeric)
  into rebuilt,same_speaker,first_ms,last_ms from jsonb_array_elements_text(turn->'sourceEventIDs') with ordinality e(value,n);
  if rebuilt is distinct from turn->>'text' or same_speaker is distinct from true then
   raise exception 'Turn wording or speaker differs from exact sources' using errcode='23514';
  end if;
  if exists(select 1 from jsonb_each(turn) f where f.key in ('startMS','endMS') and jsonb_typeof(f.value) not in ('number','null')) or
     (turn->>'startMS')::numeric is distinct from first_ms or (turn->>'endMS')::numeric is distinct from last_ms then
   raise exception 'Turn timing differs from exact sources' using errcode='23514';
  end if;
 end loop;
 if prior->>'schemaVersion'='2' then
  if jsonb_typeof(prior->'sourcePieces') is distinct from 'object' then
   raise exception 'Prior checkpoint needs source-proof review' using errcode='23514';
  end if;
  for event in select jsonb_object_keys(prior->'sourcePieces') loop
   if pieces->>event is distinct from prior->'sourcePieces'->>event then
    raise exception 'Original exact caption replaced' using errcode='23514';
   end if;
  end loop;
  for old_turn in select value from jsonb_array_elements(prior->'turns') loop
   select value into candidate from jsonb_array_elements(session_payload->'turns') where value->>'id'=old_turn->>'id';
   if candidate->>'speaker' is distinct from old_turn->>'speaker' or not exists(
      select 1 from jsonb_array_elements_text(candidate->'sourceEventIDs') e
      where old_turn->'sourceEventIDs' ? e.value) then
    raise exception 'Original turn identity or speaker replaced' using errcode='23514';
   end if;
  end loop;
 elsif prior is not null then
  -- An old writer may upload fragments before the new checkpoint for the same session.
  -- Compare their original fields, not merely the presence of their event IDs.
  for old_turn in select value from jsonb_array_elements(prior->'turns') loop
   for event in select value from jsonb_array_elements_text(old_turn->'fragmentIDs') loop
    select payload into original from public.transcript_fragments
     where user_id=auth.uid() and record_key=event and conversation_key=sid;
    piece:=(pieces->>substring(event from length(sid)+2))::jsonb;
    if original is null or piece is null then raise exception 'Legacy source proof missing' using errcode='23514'; end if;
    foreach field in array array['speaker','text','sequence','startMS','endMS','receivedAt'] loop
     if original ? field and original->field is distinct from piece->field then
      raise exception 'Legacy source wording or identity replaced' using errcode='23514';
     end if;
    end loop;
   end loop;
  end loop;
 end if;
end $$;
revoke all on function public.validate_daily_turn_sources(jsonb,jsonb) from public,anon;
grant execute on function public.validate_daily_turn_sources(jsonb,jsonb) to authenticated;

-- Preserve staged sessions against legacy refresh without undoing an earlier offline insertion.
create or replace function public.retain_staged_turn_sessions() returns trigger
language plpgsql security invoker set search_path='' as $$
declare item jsonb; candidate jsonb; merged jsonb:='[]'; position integer;
begin
 if not exists(select 1 from jsonb_array_elements(old.payload->'sessions') s where s->>'schemaVersion'='2') then return new; end if;
 for item in select value from jsonb_array_elements(old.payload->'sessions') loop
  select value into candidate from jsonb_array_elements(new.payload->'sessions') where value->>'conversationID'=item->>'conversationID';
  if item->>'schemaVersion'='2' and candidate->>'schemaVersion' is distinct from '2' then candidate:=item; end if;
  merged:=merged||jsonb_build_array(coalesce(candidate,item));
 end loop;
 for item in select value from jsonb_array_elements(new.payload->'sessions') loop
  if not exists(select 1 from jsonb_array_elements(old.payload->'sessions') s where s->>'conversationID'=item->>'conversationID') then
   select coalesce(min(n) filter(where (s->>'startedAt')::numeric>(item->>'startedAt')::numeric),jsonb_array_length(merged)+1)
    into position from jsonb_array_elements(merged) with ordinality x(s,n);
   select jsonb_agg(s order by n) into merged from (
    select s,n::numeric from jsonb_array_elements(merged) with ordinality x(s,n)
    union all select item,position::numeric-0.5
   ) ordered;
  end if;
 end loop;
 new.payload:=jsonb_set(new.payload,'{sessions}',merged);
 if new.payload=old.payload then return null; end if;
 return new;
end $$;

create or replace function public.checkpoint_daily_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); day date; sid text; current_document jsonb; sessions jsonb; prior jsonb;
 rev bigint; position integer; turn jsonb; old_turn jsonb; hashes jsonb; event text;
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
