-- NOT DEPLOYED. Explicit owner approval required before hosted apply; isolated tests only so far.
-- Staging only: no data rewrite, backfill, deletion or change to original source tables.
-- Legacy refreshes must not replace a newer turn-based session in the same daily row.
create function public.retain_staged_turn_sessions() returns trigger
language plpgsql security invoker set search_path='' as $$
declare item jsonb; candidate jsonb; merged jsonb:='[]';
begin
 if not exists(select 1 from jsonb_array_elements(old.payload->'sessions') s where s->>'schemaVersion'='2') then return new; end if;
 for item in select value from jsonb_array_elements(old.payload->'sessions') loop
  select value into candidate from jsonb_array_elements(new.payload->'sessions') where value->>'conversationID'=item->>'conversationID';
  if item->>'schemaVersion'='2' and candidate->>'schemaVersion' is distinct from '2' then candidate:=item; end if;
  merged:=merged||jsonb_build_array(coalesce(candidate,item));
 end loop;
 for item in select value from jsonb_array_elements(new.payload->'sessions') loop
  if not exists(select 1 from jsonb_array_elements(old.payload->'sessions') s where s->>'conversationID'=item->>'conversationID') then merged:=merged||jsonb_build_array(item); end if;
 end loop;
 new.payload:=jsonb_set(new.payload,'{sessions}',merged);
 if new.payload=old.payload then return null; end if;
 return new;
end $$;
revoke all on function public.retain_staged_turn_sessions() from public,anon,authenticated;
create trigger retain_staged_turns before update on public.daily_conversations for each row execute function public.retain_staged_turn_sessions();

create function public.checkpoint_daily_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); day date; sid text; current_document jsonb; sessions jsonb; prior jsonb;
 rev bigint; position integer; turn jsonb; old_turn jsonb; hashes jsonb; event text; last_start numeric;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if expected_revision is null or not (session_payload ?& array['schemaVersion','conversationID','dayKey','timeZone','startedAt','state','revision','turns','sourceHashes','playback']) or jsonb_typeof(session_payload) is distinct from 'object' or session_payload->>'schemaVersion' is distinct from '2'
 or jsonb_typeof(session_payload->'turns') is distinct from 'array' or jsonb_typeof(session_payload->'sourceHashes') is distinct from 'object'
 or jsonb_typeof(session_payload->'startedAt') is distinct from 'number' or jsonb_typeof(session_payload->'revision') is distinct from 'number'
 or session_payload->>'state' is null or session_payload->>'state' not in ('capturing','ended','interrupted') or expected_revision<0 then raise exception 'Invalid checkpoint'; end if;
 sid:=session_payload->>'conversationID'; perform sid::uuid;
 day:=(session_payload->>'dayKey')::date;
 if sid is null or day is null or day::text<>session_payload->>'dayKey' then raise exception 'Invalid session/day'; end if;
 rev:=(session_payload->>'revision')::bigint;
 if rev<=0 or rev::numeric<>(session_payload->>'revision')::numeric then raise exception 'Invalid checkpoint revision'; end if;
 hashes:=session_payload->'sourceHashes';
 if exists(select 1 from jsonb_each_text(hashes) h where h.key='' or h.value is null or h.value !~ '^[a-f0-9]{64}$') then raise exception 'Invalid caption identity'; end if;
 for turn in select value from jsonb_array_elements(session_payload->'turns') loop
  if turn->>'speaker' is null or not (turn ?& array['id','sessionID','speaker','text','sourceEventIDs','interrupted','heard']) or turn->>'speaker' not in ('user','assistant') or turn->>'id' is null or turn->>'id'=''
   or turn->>'sessionID' is distinct from sid or jsonb_typeof(turn->'text') is distinct from 'string'
   or jsonb_typeof(turn->'sourceEventIDs') is distinct from 'array'
   or jsonb_typeof(turn->'interrupted') is distinct from 'boolean'
   or turn->>'heard' is distinct from 'unverified' then raise exception 'Invalid turn'; end if;
 end loop;
 if (select count(*) from jsonb_array_elements(session_payload->'turns'))<>(select count(distinct t->>'id') from jsonb_array_elements(session_payload->'turns') t)
 then raise exception 'Duplicate turn'; end if;
 if (select count(*) from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e)
  <> (select count(distinct e.value) from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e)
 or (select count(*) from jsonb_object_keys(hashes))<>(select count(*) from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e)
 or exists(select 1 from jsonb_array_elements(session_payload->'turns') t cross join lateral jsonb_array_elements_text(t->'sourceEventIDs') e where not hashes ? e.value)
 then raise exception 'Missing or repeated caption identity'; end if;
 -- Session identity cannot be replayed under another date, including simultaneous requests.
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'turn_session'||sid,0));
 if exists(select 1 from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->'sessions') x
  where d.user_id=uid and d.day_key<>day and x->>'conversationID'=sid) then
  raise exception 'Session is already pinned to another date' using errcode='23514';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'daily_conversations'||day::text,0));
 select payload into current_document from public.daily_conversations where user_id=uid and day_key=day for update;
 sessions:=coalesce(current_document->'sessions','[]');
 select value,ordinality::integer-1 into prior,position from jsonb_array_elements(sessions) with ordinality where value->>'conversationID'=sid;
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
  else
   select (s->>'startedAt')::numeric into last_start from jsonb_array_elements(sessions) with ordinality x(s,n) order by n desc limit 1;
   if last_start>(session_payload->>'startedAt')::numeric then raise exception 'Earlier offline session needs review; previous order kept' using errcode='40001'; end if;
  end if;
 end if;
 if prior is null then sessions:=sessions||jsonb_build_array(session_payload);
 else sessions:=jsonb_set(sessions,array[position::text],session_payload); end if;
 insert into public.daily_conversations(user_id,record_key,day_key,payload)
 values(uid,day::text,day,jsonb_build_object('dayKey',day::text,'sessions',sessions))
 on conflict(user_id,record_key) do update set payload=excluded.payload,revision=daily_conversations.revision+1,updated_at=now();
 return jsonb_build_object('revision',rev);
end $$;
revoke all on function public.checkpoint_daily_conversation(jsonb,bigint) from public,anon;
grant execute on function public.checkpoint_daily_conversation(jsonb,bigint) to authenticated;
