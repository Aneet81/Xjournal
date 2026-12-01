-- Version 4 stores a single transcript; existing version-3 history stays readable.
-- No rows are rewritten/deleted by this migration. Rollback requires retaining the
-- version-4 reader while any version-4 row exists; never reinstall an old writer.
create function public.validate_legacy_session_document(s jsonb) returns void
language plpgsql security invoker set search_path='' as $$
declare t jsonb; day date; sid text:=s->>'conversationID';
begin
 if jsonb_typeof(s) is distinct from 'object' or s->>'schemaVersion' is distinct from '3' or
    not (s ?& array['schemaVersion','conversationID','dayKey','timeZone','startedAt','state','revision','turns','playback']) or
    exists(select 1 from jsonb_object_keys(s) k where k not in ('schemaVersion','conversationID','dayKey','timeZone','startedAt','endedAt','recoveryObservedAt','state','revision','turns','playback')) or
    jsonb_typeof(s->'schemaVersion') is distinct from 'number' or
    jsonb_typeof(s->'conversationID') is distinct from 'string' or
    sid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or
    jsonb_typeof(s->'dayKey') is distinct from 'string' or
    jsonb_typeof(s->'timeZone') is distinct from 'string' or
    (not exists(select 1 from pg_timezone_names where name=s->>'timeZone') and s->>'timeZone'<>'legacy_unrecorded') or
    jsonb_typeof(s->'startedAt') is distinct from 'number' or abs((s->>'startedAt')::numeric)>1.7976931348623157e308 or
    jsonb_typeof(s->'revision') is distinct from 'number' or (s->>'revision')::numeric<1 or
    (s->>'revision')::numeric>9223372036854775807 or trunc((s->>'revision')::numeric)<>(s->>'revision')::numeric or
    s->>'state' is null or s->>'state' not in ('capturing','ended','interrupted') or
    jsonb_typeof(s->'turns') is distinct from 'array' then
  raise exception 'Invalid compact session' using errcode='23514';
 end if;
 perform sid::uuid;day:=(s->>'dayKey')::date;
 if day::text<>s->>'dayKey' or s->>'state'='ended' and jsonb_typeof(s->'endedAt') is distinct from 'number' or
    exists(select 1 from jsonb_each(s) f where f.key in ('endedAt','recoveryObservedAt') and
      (jsonb_typeof(f.value) not in ('number','null') or jsonb_typeof(f.value)='number' and abs((f.value::text)::numeric)>1.7976931348623157e308)) then
  raise exception 'Invalid session date/status' using errcode='23514';
 end if;
 if jsonb_typeof(s->'playback') is distinct from 'object' or not ((s->'playback') ?& array['playedFrames','queuedFrames','stopped','interrupted']) or
    exists(select 1 from jsonb_each(s->'playback') f where
      f.key in ('playedFrames','queuedFrames') and (jsonb_typeof(f.value) is distinct from 'number' or
        (f.value::text)::numeric<0 or (f.value::text)::numeric>9223372036854775807 or trunc((f.value::text)::numeric)<>(f.value::text)::numeric) or
      f.key in ('stopped','interrupted') and jsonb_typeof(f.value) is distinct from 'boolean') then
  raise exception 'Invalid playback status' using errcode='23514';
 end if;
 for t in select value from jsonb_array_elements(s->'turns') loop
  if jsonb_typeof(t) is distinct from 'object' or
     not (t ?& array['id','speaker','text','receivedAt','interrupted','completion','boundary','interruptionStatus','heard']) or
     exists(select 1 from jsonb_object_keys(t) k where k not in ('id','speaker','text','startMS','endMS','receivedAt','interrupted','completion','boundary','interruptionStatus','heard')) or
     jsonb_typeof(t->'id') is distinct from 'string' or left(lower(t->>'id'),length(sid)+1)<>lower(sid)||':' or
     t->>'speaker' is null or t->>'speaker' not in ('user','assistant') or jsonb_typeof(t->'text') is distinct from 'string' or
     jsonb_typeof(t->'receivedAt') is distinct from 'number' or abs((t->>'receivedAt')::numeric)>1.7976931348623157e308 or
     jsonb_typeof(t->'interrupted') is distinct from 'boolean' or t->>'heard' is distinct from 'unverified' or
     t->>'completion' is null or t->>'completion' not in ('provisional','session_closed','interrupted','uncertain_after_interruption') or
     s->>'state'='ended' and t->>'completion'='provisional' or
     t->>'boundary' is null or t->>'boundary' not in ('speaker_change_inferred','overlap_inferred') or
     t->>'interruptionStatus' is null or t->>'interruptionStatus' not in ('none_observed','output_stopped_with_audio_queued','possible_session_interruption') or
     exists(select 1 from jsonb_each(t) f where f.key in ('startMS','endMS') and
      (jsonb_typeof(f.value) not in ('number','null') or jsonb_typeof(f.value)='number' and
       ((f.value::text)::numeric<0 or (f.value::text)::numeric>1.7976931348623157e308))) or
     (t->>'startMS')::numeric>(t->>'endMS')::numeric then
   raise exception 'Invalid assembled turn' using errcode='23514';
  end if;
 end loop;
 if (select count(*) from jsonb_array_elements(s->'turns'))<>(select count(distinct e.value->>'id') from jsonb_array_elements(s->'turns') e(value)) then
  raise exception 'Duplicate turn identity' using errcode='23514';
 end if;
end $$;
revoke all on function public.validate_legacy_session_document(jsonb) from public,anon;
grant execute on function public.validate_legacy_session_document(jsonb) to authenticated;


create or replace function public.validate_session_document(s jsonb) returns void
language plpgsql security invoker set search_path='' as $$
declare sid text:=s->>'conversationID'; d date; off bigint;
begin
 if s->>'schemaVersion'='3' then perform public.validate_legacy_session_document(s); return; end if;
 if jsonb_typeof(s) is distinct from 'object' or s->>'schemaVersion' is distinct from '4' or jsonb_typeof(s->'schemaVersion') is distinct from 'number' or
    not (s ?& array['schemaVersion','conversationID','revision','dayKey','startedAt','state','transcript']) or
    exists(select 1 from jsonb_object_keys(s) k where k not in ('schemaVersion','conversationID','revision','dayKey','startedAt','endedAt','state','transcript','recoveryStartUTF8')) or
    jsonb_typeof(s->'conversationID') is distinct from 'string' or
    sid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or
    jsonb_typeof(s->'transcript') is distinct from 'string' or
    jsonb_typeof(s->'revision') is distinct from 'number' or (s->>'revision')::numeric<1 or
    (s->>'revision')::numeric>9223372036854775807 or trunc((s->>'revision')::numeric)<>(s->>'revision')::numeric or
    jsonb_typeof(s->'dayKey') is distinct from 'string' or
    jsonb_typeof(s->'startedAt') is distinct from 'number' or abs((s->>'startedAt')::numeric)>1.7976931348623157e308 or
    s->>'state' is null or s->>'state' not in ('capturing','ended','interrupted') then
  raise exception 'Invalid full transcript package' using errcode='23514';
 end if;
 d:=(s->>'dayKey')::date;
 if d::text<>s->>'dayKey' or
    s->>'state'='ended' and jsonb_typeof(s->'endedAt') is distinct from 'number' or
    s ? 'endedAt' and (jsonb_typeof(s->'endedAt') is distinct from 'number' or
     abs((s->>'endedAt')::numeric)>1.7976931348623157e308 or (s->>'endedAt')::numeric<(s->>'startedAt')::numeric) then
  raise exception 'Invalid session date/status' using errcode='23514';
 end if;
 if s ? 'recoveryStartUTF8' then
  if jsonb_typeof(s->'recoveryStartUTF8') is distinct from 'number' or
     (s->>'recoveryStartUTF8')::numeric<0 or
     (s->>'recoveryStartUTF8')::numeric>octet_length(s->>'transcript') or
     trunc((s->>'recoveryStartUTF8')::numeric)<>(s->>'recoveryStartUTF8')::numeric then
   raise exception 'Invalid recovery boundary' using errcode='23514';
  end if;
  off:=(s->>'recoveryStartUTF8')::bigint;
  if off>0 and get_byte(convert_to(s->>'transcript','UTF8'),off::int-1)<>10 then
   raise exception 'Recovery must follow the live transcript separator' using errcode='23514';
  end if;
  perform convert_from(substring(convert_to(s->>'transcript','UTF8') from 1 for off::int),'UTF8');
  perform convert_from(substring(convert_to(s->>'transcript','UTF8') from off::int+1),'UTF8');
 end if;
end $$;
revoke all on function public.validate_session_document(jsonb) from public,anon;
grant execute on function public.validate_session_document(jsonb) to authenticated;

-- Shared write guard. Completed organization freezes its exact source version.
create or replace function public.guard_session_conversation() returns trigger
language plpgsql security invoker set search_path='' as $$
declare previous_text text;
begin
 perform public.validate_session_document(new.payload);
 if new.record_key<>(new.conversation_key::uuid)::text or
    new.payload->>'conversationID'<>new.conversation_key or new.payload->>'dayKey'<>new.day_key::text or
    (new.payload->>'revision')::bigint<>new.revision then
  raise exception 'Session envelope mismatch' using errcode='23514';
 end if;
 if tg_op='UPDATE' then
  if old.payload->>'schemaVersion'='4' and new.payload->>'schemaVersion'<>'4' then
   raise exception 'Full transcript cannot be downgraded' using errcode='23514';
  end if;
  if new.user_id<>old.user_id or new.record_key<>old.record_key or new.conversation_key<>old.conversation_key or new.day_key<>old.day_key or
     new.payload->'startedAt' is distinct from old.payload->'startedAt' or
     (new.payload->>'schemaVersion'='3' and new.payload->'timeZone' is distinct from old.payload->'timeZone') then
   raise exception 'Session identity is immutable' using errcode='23514';
  end if;
  if new.payload=old.payload then return null; end if;
  if new.revision<=old.revision then raise exception 'Stale session' using errcode='40001'; end if;
  if exists(select 1 from public.session_contributions where user_id=old.user_id and session_key=old.record_key) then
   raise exception 'Organized session source is immutable' using errcode='23514';
  end if;
  if old.payload->>'state'<>'capturing' then
   if new.payload->>'schemaVersion'<>'4' or new.payload->'endedAt' is distinct from old.payload->'endedAt' or new.payload->'state' is distinct from old.payload->'state' then
    raise exception 'Closed session metadata is immutable' using errcode='23514';
   end if;
   if old.payload->>'schemaVersion'='4' then previous_text:=old.payload->>'transcript';
   else
    select coalesce(string_agg((case t.value->>'speaker' when 'user' then 'User' else 'Assistant' end)||': '||(t.value->>'text'),E'\n' order by t.n),'') into previous_text
    from jsonb_array_elements(old.payload->'turns') with ordinality t(value,n);
   end if;
   if left(new.payload->>'transcript',length(previous_text))<>previous_text then
    raise exception 'Closed live transcript must be retained' using errcode='23514';
   end if;
  end if;
 end if;
 return new;
end $$;
revoke all on function public.guard_session_conversation() from public,anon,authenticated;

create function public.checkpoint_legacy_session_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); sid text; prior jsonb; rev bigint; legacy jsonb;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if session_payload->>'schemaVersion' is distinct from '3' then raise exception 'Legacy format required' using errcode='23514'; end if;
 perform public.validate_session_document(session_payload);
 if expected_revision is null or expected_revision<0 then raise exception 'Expected revision required' using errcode='23514'; end if;
 sid:=session_payload->>'conversationID';rev:=(session_payload->>'revision')::bigint;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'turn_session'||(sid::uuid)::text,0));
 select payload into prior from public.session_conversations where user_id=uid and record_key=(sid::uuid)::text for update;
 -- On a lost acknowledgement from the previous staged protocol, compare a compact projection only.
 if prior is null then
  select x.value into legacy from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->'sessions') x
   where d.user_id=uid and lower(x.value->>'conversationID')=lower(sid) and x.value->>'schemaVersion'='2';
  if legacy is not null then
   select (legacy-array['sourcePieces','sourceHashes','integrityWarning'])||jsonb_build_object('schemaVersion',3,'turns',coalesce(jsonb_agg(t.value-array['sessionID','sourceEventIDs','changedAtRevision'] order by t.n),'[]'))
    into prior from jsonb_array_elements(legacy->'turns') with ordinality t(value,n);
  end if;
 end if;
 if prior is not null then
  if prior=session_payload then
   insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
   values(uid,(sid::uuid)::text,(session_payload->>'dayKey')::date,sid,session_payload,rev) on conflict(user_id,record_key) do nothing;
   return jsonb_build_object('revision',rev);
  end if;
  if prior->>'conversationID'<>sid or prior->'dayKey' is distinct from session_payload->'dayKey' or
     prior->'startedAt' is distinct from session_payload->'startedAt' or prior->'timeZone' is distinct from session_payload->'timeZone' then
   raise exception 'Session identity is immutable' using errcode='23514';
  end if;
  if (prior->>'revision')::bigint<>expected_revision or rev<=expected_revision then raise exception 'Stale session checkpoint' using errcode='40001'; end if;
  if prior->>'state'<>'capturing' then raise exception 'Closed session is immutable' using errcode='23514'; end if;
 elsif expected_revision<>0 then raise exception 'Unknown session revision' using errcode='40001';
 end if;
 -- Full replacement is intentional: late events can split provisional turns. CAS selects one
 -- accepted lineage; original caption proof verification remains on the phone, not duplicated here.
 insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
 values(uid,(sid::uuid)::text,(session_payload->>'dayKey')::date,sid,session_payload,rev)
 on conflict(user_id,record_key) do update set payload=excluded.payload,revision=excluded.revision,updated_at=now();
 return jsonb_build_object('revision',rev);
end $$;
revoke all on function public.checkpoint_legacy_session_conversation(jsonb,bigint) from public,anon;
grant execute on function public.checkpoint_legacy_session_conversation(jsonb,bigint) to authenticated;

create or replace function public.checkpoint_session_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); sid text; prior jsonb; rev bigint;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if session_payload->>'schemaVersion'='3' then return public.checkpoint_legacy_session_conversation(session_payload,expected_revision)||jsonb_build_object('conversationID',session_payload->>'conversationID'); end if;
 perform public.validate_session_document(session_payload);
 if expected_revision is null or expected_revision<0 then raise exception 'Expected revision required' using errcode='23514'; end if;
 sid:=session_payload->>'conversationID'; rev:=(session_payload->>'revision')::bigint;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'turn_session'||(sid::uuid)::text,0));
 select payload into prior from public.session_conversations where user_id=uid and record_key=(sid::uuid)::text for update;
 if prior=session_payload then return jsonb_build_object('conversationID',sid,'revision',rev); end if;
 if coalesce((prior->>'revision')::bigint,0)<>expected_revision or rev<=expected_revision then
  raise exception 'Stale session checkpoint' using errcode='40001';
 end if;
 insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
 values(uid,(sid::uuid)::text,(session_payload->>'dayKey')::date,sid,session_payload,rev)
 on conflict(user_id,record_key) do update set payload=excluded.payload,revision=excluded.revision,updated_at=now();
 return jsonb_build_object('conversationID',sid,'revision',rev);
end $$;
revoke all on function public.checkpoint_session_conversation(jsonb,bigint) from public,anon;
grant execute on function public.checkpoint_session_conversation(jsonb,bigint) to authenticated;

-- Bind a new-format organized result to exactly the source revision used by the phone.
-- FOR UPDATE serializes receipt insertion with late source changes, unlike KEY SHARE.
create or replace function public.guard_session_contribution() returns trigger
language plpgsql security invoker set search_path='' as $$
declare parent_revision bigint; parent_format text;
begin
 if current_user='authenticated' and (new.user_id is distinct from auth.uid() or not public.is_journal_owner()) then
  raise exception 'Owner sign-in required' using errcode='42501';
 end if;
 select revision,payload->>'schemaVersion' into parent_revision,parent_format from public.session_conversations
  where user_id=new.user_id and record_key=lower(new.conversation_key) and day_key=new.day_key
   and payload->>'state' in ('ended','interrupted') for update;
 if parent_revision is null then raise exception 'Closed session source required before receipt' using errcode='23503'; end if;
 if parent_format='4' and (jsonb_typeof(new.payload->'sourceRevision') is distinct from 'number' or
    (new.payload->>'sourceRevision')::numeric<>parent_revision) then
  raise exception 'Organization source revision does not match' using errcode='23514';
 end if;
 new.source_revision:=parent_revision;
 if tg_op='UPDATE' and (new.user_id<>old.user_id or new.record_key<>old.record_key or
    new.conversation_key<>old.conversation_key or new.day_key<>old.day_key) then
  raise exception 'Receipt identity is immutable' using errcode='23514';
 end if;
 return new;
end $$;
revoke all on function public.guard_session_contribution() from public,anon,authenticated;
