-- Additive compact session storage; no historical rewrite or deletion.
create table public.session_conversations (
 user_id uuid not null references auth.users(id), record_key text not null,
 day_key date not null, conversation_key text not null, payload jsonb not null,
 revision bigint not null check(revision>0), updated_at timestamptz not null default now(),
 primary key(user_id,record_key), check(record_key=(conversation_key::uuid)::text)
);
create index session_conversations_owner_day on public.session_conversations(user_id,day_key,record_key);
alter table public.session_conversations enable row level security;
grant select,insert,update on public.session_conversations to authenticated;
revoke all on public.session_conversations from anon;
create policy session_owner_read on public.session_conversations for select to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner());
create policy session_owner_insert on public.session_conversations for insert to authenticated
 with check(user_id=(select auth.uid()) and public.is_journal_owner());
create policy session_owner_update on public.session_conversations for update to authenticated
 using(user_id=(select auth.uid()) and public.is_journal_owner())
 with check(user_id=(select auth.uid()) and public.is_journal_owner());

-- Validate the compact native contract, not a second cloud collection of caption pieces.
create function public.validate_session_document(s jsonb) returns void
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
revoke all on function public.validate_session_document(jsonb) from public,anon;
grant execute on function public.validate_session_document(jsonb) to authenticated;

create function public.guard_session_conversation() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 perform public.validate_session_document(new.payload);
 if new.record_key<>(new.payload->>'conversationID')::uuid::text or new.conversation_key<>new.payload->>'conversationID' or
    new.day_key::text<>new.payload->>'dayKey' or new.revision<>(new.payload->>'revision')::bigint then
  raise exception 'Session envelope mismatch' using errcode='23514';
 end if;
 if tg_op='UPDATE' then
  if new.user_id<>old.user_id or new.record_key<>old.record_key or new.conversation_key<>old.conversation_key or new.day_key<>old.day_key or
     new.payload->'startedAt' is distinct from old.payload->'startedAt' or new.payload->'timeZone' is distinct from old.payload->'timeZone' then
   raise exception 'Session identity is immutable' using errcode='23514';
  end if;
  if new.payload=old.payload then return null; end if;
  if old.payload->>'state'<>'capturing' or new.revision<=old.revision then
   raise exception 'Closed or stale session' using errcode='40001';
  end if;
 end if;
 return new;
end $$;
revoke all on function public.guard_session_conversation() from public,anon,authenticated;
create trigger validate_session_conversation before insert or update on public.session_conversations
 for each row execute function public.guard_session_conversation();

create function public.checkpoint_session_conversation(session_payload jsonb, expected_revision bigint) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); sid text; prior jsonb; rev bigint; legacy jsonb;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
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
revoke all on function public.checkpoint_session_conversation(jsonb,bigint) from public,anon;
grant execute on function public.checkpoint_session_conversation(jsonb,bigint) to authenticated;
