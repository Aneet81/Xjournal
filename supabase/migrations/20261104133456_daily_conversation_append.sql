-- Derived daily dialogue. Original sessions, fragments and contribution receipts remain intact.
create table public.daily_conversations (
 user_id uuid not null references auth.users(id), record_key text not null,
 day_key date not null, conversation_key text,
 payload jsonb not null, revision bigint not null default 1 check(revision>0),
 updated_at timestamptz not null default now(),
 primary key(user_id,record_key), unique(user_id,day_key),
 check(record_key=day_key::text and jsonb_typeof(payload)='object')
);
alter table public.daily_conversations enable row level security;
revoke all on public.daily_conversations from public,anon,authenticated;
grant select,insert,update on public.daily_conversations to authenticated;
create policy owner_select on public.daily_conversations for select to authenticated using ((select auth.uid())=user_id and (select public.is_journal_owner()));
create policy owner_insert on public.daily_conversations for insert to authenticated with check ((select auth.uid())=user_id and (select public.is_journal_owner()));
create policy owner_update on public.daily_conversations for update to authenticated using ((select auth.uid())=user_id and (select public.is_journal_owner())) with check ((select auth.uid())=user_id and (select public.is_journal_owner()));
create index transcript_session_order on public.transcript_fragments(user_id,conversation_key,((payload->>'sequence')::integer));
create index conversations_day on public.conversations(user_id,day_key);

-- Invoker rights retain owner RLS; the client cannot refresh someone else's day.
create function public.refresh_daily_conversation(requested_day date) returns void
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); document jsonb;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'daily_conversations'||requested_day::text,0));
 with ordered as (
  select f.*, row_number() over(partition by f.conversation_key order by
   coalesce((f.payload->>'startMS')::numeric,(f.payload->>'sequence')::numeric),
   (f.payload->>'sequence')::integer,f.record_key) as position
  from public.transcript_fragments f join public.conversations c
   on c.user_id=f.user_id and c.record_key=f.conversation_key
  where c.user_id=uid and c.day_key=requested_day
 ), boundaries as (
  select *,case when lag(payload->>'speaker') over(partition by conversation_key order by position)
   is distinct from payload->>'speaker' then 1 else 0 end as new_turn from ordered
 ), grouped as (
  select *,sum(new_turn) over(partition by conversation_key order by position) as turn from boundaries
 ), turns as (
  select conversation_key,turn,min(position) as first_position,
   jsonb_build_object('speaker',min(payload->>'speaker'),'text',string_agg(payload->>'text','' order by position),
    'fragmentIDs',jsonb_agg(record_key order by position)) as dialogue
  from grouped group by conversation_key,turn
 ), sessions as (
  select c.record_key,c.payload,
   jsonb_build_object('conversationID',c.record_key,'startedAt',c.payload->'startedAt',
    'endedAt',c.payload->'endedAt','state',c.payload->'state',
    'expectedFragments',c.payload->'nextSequence',
    'receivedFragments',(select count(*) from ordered o where o.conversation_key=c.record_key),
    'captureComplete',coalesce((c.payload->>'closeConfirmed')::boolean,false)
     and (select count(*) from ordered o where o.conversation_key=c.record_key)=coalesce((c.payload->>'nextSequence')::integer,-1)
     and not exists(select 1 from generate_series(0,coalesce((c.payload->>'nextSequence')::integer,0)-1) n
      where not exists(select 1 from ordered o where o.conversation_key=c.record_key and (o.payload->>'sequence')::integer=n)),
    'recoveredUserWords',c.payload->'recoveredUserWords',
    'turns',coalesce((select jsonb_agg(dialogue order by first_position) from turns t where t.conversation_key=c.record_key),'[]'::jsonb)) as session
  from public.conversations c where c.user_id=uid and c.day_key=requested_day
 ) select jsonb_build_object('dayKey',requested_day::text,'sessions',coalesce(jsonb_agg(session order by (payload->>'startedAt')::numeric,record_key),'[]'::jsonb))
 into document from sessions;
 insert into public.daily_conversations(user_id,record_key,day_key,payload)
 values(uid,requested_day::text,requested_day,document)
 on conflict(user_id,record_key) do update set payload=excluded.payload,revision=daily_conversations.revision+1,updated_at=now()
 where daily_conversations.payload is distinct from excluded.payload;
end $$;
revoke all on function public.refresh_daily_conversation(date) from public,anon;
grant execute on function public.refresh_daily_conversation(date) to authenticated;

-- Transport identities are immutable. Corrections belong in new turns/sessions, never overwrite old speech.
create function public.preserve_voice_sources() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.user_id is distinct from old.user_id or new.record_key is distinct from old.record_key
  or new.day_key is distinct from old.day_key or new.conversation_key is distinct from old.conversation_key
  or new.payload is distinct from old.payload then
  raise exception 'Original voice source is immutable' using errcode='23514';
 end if;
 return new;
end $$;
revoke all on function public.preserve_voice_sources() from public,anon,authenticated;
create trigger preserve_transcript before update on public.transcript_fragments for each row execute function public.preserve_voice_sources();
create trigger preserve_contribution before update on public.journal_contributions for each row execute function public.preserve_voice_sources();

create or replace function public.sync_journal_records(records jsonb) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare r jsonb; t text; existing jsonb; rev bigint; result jsonb := '[]'; uid uuid := auth.uid(); touched date[] := '{}'; d date;
begin
 if uid is null or not public.is_journal_owner() then raise exception 'Owner sign-in required' using errcode='42501'; end if;
 if jsonb_typeof(records) <> 'array' or jsonb_array_length(records) > 100 then raise exception 'Invalid batch'; end if;
 -- Serialize this owner's bounded batch, including absent daily rows; no cross-day lock inversion.
 perform pg_advisory_xact_lock(hashtextextended(uid::text || 'voice_sync',0));
 for r in select value from jsonb_array_elements(records) loop
  if not (r ? 'expected_revision') or jsonb_typeof(r->'expected_revision') <> 'number' or (r->>'expected_revision')::bigint < 0 then raise exception 'Expected revision required'; end if;
  t := r->>'table';
  if t not in ('journal_entries','daily_findings','conversations','transcript_fragments','journal_contributions','import_batches') then raise exception 'Unknown record type'; end if;
  d := (r->>'day_key')::date;
  if t='transcript_fragments' then
   select day_key into d from public.conversations where user_id=uid and record_key=r->>'conversation_key';
  end if;
  if t in ('conversations','transcript_fragments') and d is not null then touched:=array_append(touched,d); end if;
  -- Serialize creation/update of this owner + record, including the absent-row case.
  perform pg_advisory_xact_lock(hashtextextended(uid::text || t || (r->>'record_key'),0));
  existing := null; rev := null;
  execute format('select payload, revision from public.%I where user_id=$1 and record_key=$2 for update',t) into existing,rev using uid,r->>'record_key';
  if existing is not null and existing = r->'payload' then
   result := result || jsonb_build_array(jsonb_build_object('table',t,'record_key',r->>'record_key','revision',rev));
   continue;
  end if;
  if coalesce(rev,0) <> (r->>'expected_revision')::bigint then raise exception 'Cloud conflict in %; refresh before retrying',t using errcode='40001'; end if;
  execute format('insert into public.%I(user_id,record_key,day_key,conversation_key,payload,revision) values($1,$2,$3,$4,$5,$6) on conflict(user_id,record_key) do update set payload=excluded.payload, revision=excluded.revision, updated_at=now() returning revision',t)
   into rev using uid,r->>'record_key',(r->>'day_key')::date,r->>'conversation_key',r->'payload',coalesce(rev,0)+1;
  result := result || jsonb_build_array(jsonb_build_object('table',t,'record_key',r->>'record_key','revision',rev));
 end loop;
 for d in select distinct unnest(touched) loop perform public.refresh_daily_conversation(d); end loop;
 return result;
end $$;
revoke all on function public.sync_journal_records(jsonb) from public, anon;
grant execute on function public.sync_journal_records(jsonb) to authenticated;

create function public.preserve_session_identity() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.user_id is distinct from old.user_id or new.record_key is distinct from old.record_key
  or new.day_key is distinct from old.day_key
  or new.payload->'id' is distinct from old.payload->'id'
  or new.payload->'startedAt' is distinct from old.payload->'startedAt'
  or coalesce((new.payload->>'nextSequence')::integer,0)<coalesce((old.payload->>'nextSequence')::integer,0) then
  raise exception 'Session identity/date and captured sequence cannot be replaced' using errcode='23514';
 end if;
 return new;
end $$;
revoke all on function public.preserve_session_identity() from public,anon,authenticated;
create trigger preserve_session before update on public.conversations for each row execute function public.preserve_session_identity();

-- Backfill only the derived representation; no original journal/session/word is changed.
do $$
declare r record;
begin
 for r in select distinct user_id,day_key from public.conversations where day_key is not null loop
  perform set_config('request.jwt.claims',jsonb_build_object('sub',r.user_id,'role','authenticated')::text,true);
  perform public.refresh_daily_conversation(r.day_key);
 end loop;
end $$;
