-- Additive derived index only. No historical enrollment, provider call or cron activation.
create extension if not exists vector with schema extensions;
create schema if not exists journal_internal;
-- Preserve existing authenticated USAGE for retirement/checkpoint RPCs. New objects stay private.
grant usage on schema journal_internal,extensions to service_role;

create table journal_internal.embedding_control (
 singleton boolean primary key default true check(singleton),
 installed_at timestamptz not null default clock_timestamp(), enabled boolean not null default false
);
insert into journal_internal.embedding_control(singleton) values(true);
create table journal_internal.embedding_jobs (
 user_id uuid not null, day_key date not null,
 source_hash text not null, source_revision bigint not null,
 model text not null default 'text-embedding-3-small' check(model='text-embedding-3-small'),
 state text not null check(state in ('pending','running','complete','empty','failed')),
 lease uuid, lease_until timestamptz, consent_id uuid,
 attempts integer not null default 0, next_attempt_at timestamptz not null default now(),
 error_code text, updated_at timestamptz not null default now(),
 primary key(user_id,day_key),
 foreign key(user_id,day_key) references public.journal_entries(user_id,day_key) on delete cascade
);
create table journal_internal.embedding_chunks (
 user_id uuid not null, day_key date not null, part integer not null check(part>=0),
 content text not null check(length(content)>0 and octet_length(content)<=4000),
 embedding extensions.vector(1536), primary key(user_id,day_key,part),
 foreign key(user_id,day_key) references journal_internal.embedding_jobs(user_id,day_key) on delete cascade
);
alter table journal_internal.embedding_control enable row level security;
alter table journal_internal.embedding_jobs enable row level security;
alter table journal_internal.embedding_chunks enable row level security;
revoke all on journal_internal.embedding_control,journal_internal.embedding_jobs,journal_internal.embedding_chunks from public,anon,authenticated;
grant select,insert,update,delete on journal_internal.embedding_jobs,journal_internal.embedding_chunks to service_role;
grant select on journal_internal.embedding_control to service_role;
create index embedding_ready on journal_internal.embedding_jobs(next_attempt_at,updated_at) where state in ('pending','running');
-- Server-owned marker survives enqueue failure, including transactions started before migration.
-- Historical rows remain NULL: recovery never silently becomes a history backfill.
alter table public.journal_entries add column embedding_requested_at timestamptz;
create index journal_embedding_recent on public.journal_entries(embedding_requested_at) where embedding_requested_at is not null;
grant select on public.journal_entries to service_role;
-- PostgreSQL row locks require UPDATE on at least one column; do not grant journal-text writes.
grant update(embedding_requested_at) on public.journal_entries to service_role;
create function journal_internal.mark_embedding_save() returns trigger
language plpgsql set search_path='' as $$begin new.embedding_requested_at:=clock_timestamp();return new;end$$;
create trigger mark_embedding_save before insert or update of payload on public.journal_entries
 for each row execute function journal_internal.mark_embedding_save();

-- Canonical version 1. Only actual displayed fields; metadata/typed originals never cause re-embedding.
create function journal_internal.embedding_text(p jsonb) returns text
language sql immutable set search_path='' as $$
 select coalesce(string_agg(label||': '||value,E'\n' order by n),'') from (
 select n,label,case when k='rating' then coalesce(nullif(p->>'ratingNumber',''),p->>'rating','') else coalesce(p->>k,'') end value
 from (values (1,'wakeUp','Wake up'),(2,'studyHours','Study hours'),(3,'workHours','Work hours'),
 (4,'didRight','Things I did right'),(5,'learned','What I learned'),(6,'forTomorrow','For tomorrow'),
 (7,'journal','Journal'),(8,'didWrong','Things I did wrong'),(9,'bedtime','Bedtime'),(10,'rating','Rating')) f(n,k,label)
 ) s where btrim(value)<>''
$$;
create function journal_internal.embedding_hash(p jsonb) returns text
language sql immutable set search_path='' as $$
 select encode(sha256(convert_to('journal-v1:'||journal_internal.embedding_text(p),'UTF8')),'hex')
$$;
-- <=1000 Unicode characters => <=4000 UTF-8 bytes => <=4000 byte-level BPE tokens.
-- Prefer paragraph/word breaks in the latter half; preserve every character exactly.
create function journal_internal.embedding_parts(p text) returns table(part integer,content text)
language plpgsql immutable set search_path='' as $$
declare remaining text:=p; piece text; boundary integer;
begin
 part:=0;
 while length(remaining)>0 loop
  piece:=left(remaining,1000);
  if length(remaining)>1000 then
   boundary:=1001-strpos(reverse(piece),E'\n');
   if boundary<500 or boundary>1000 then boundary:=1001-strpos(reverse(piece),' ');end if;
   if boundary between 500 and 1000 then piece:=left(piece,boundary);end if;
  end if;
  content:=piece;return next;part:=part+1;remaining:=substr(remaining,length(piece)+1);
 end loop;
end $$;

create function journal_internal.enqueue_embedding(p_owner uuid,p_day date,p_payload jsonb,p_revision bigint) returns void
language plpgsql set search_path='' as $$
declare h text:=journal_internal.embedding_hash(p_payload); changed boolean;
begin
 insert into journal_internal.embedding_jobs(user_id,day_key,source_hash,source_revision,state)
 values(p_owner,p_day,h,p_revision,case when journal_internal.embedding_text(p_payload)='' then 'empty' else 'pending' end)
 on conflict(user_id,day_key) do update set source_hash=excluded.source_hash,source_revision=excluded.source_revision,
 state=excluded.state,lease=null,lease_until=null,consent_id=null,attempts=0,next_attempt_at=now(),error_code=null,updated_at=now()
 where journal_internal.embedding_jobs.source_hash<>excluded.source_hash;
 changed:=found;
 if changed then delete from journal_internal.embedding_chunks where user_id=p_owner and day_key=p_day;end if;
end $$;
create function journal_internal.journal_embedding_event() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 -- This subtransaction deliberately cannot roll back the parent journal on queue failure.
 begin
  perform journal_internal.enqueue_embedding(new.user_id,new.day_key,new.payload,new.revision);
 exception when others then raise warning 'Journal embedding enqueue deferred';
 end;
 return new;
end $$;
create trigger journal_embedding_event after insert or update of payload on public.journal_entries
 for each row execute function journal_internal.journal_embedding_event();

-- Production has these privacy tables; missing prerequisites fail closed, never guess consent/deletion.
create function journal_internal.embedding_allowed(p_owner uuid,p_day date,p_grant uuid) returns boolean
language plpgsql set search_path='' as $$
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 return public.hwmt_ai_sharing_allowed(p_owner,p_grant)
 and not exists(select 1 from journal_internal.account_deletions where user_id=p_owner)
 and not exists(select 1 from journal_internal.day_deletions where user_id=p_owner and day_key=p_day and (deleted or generation<>0));
end $$;

create function public.reconcile_journal_embeddings() returns integer
language plpgsql security invoker set search_path='' as $$
declare e record;n integer:=0;
begin
 for e in select j.* from public.journal_entries j
 where j.embedding_requested_at is not null and not exists(select 1 from journal_internal.embedding_jobs b
 where b.user_id=j.user_id and b.day_key=j.day_key and b.source_hash=journal_internal.embedding_hash(j.payload))
 order by j.embedding_requested_at,j.user_id,j.day_key limit 100 for share of j skip locked loop
  perform journal_internal.enqueue_embedding(e.user_id,e.day_key,e.payload,e.revision);n:=n+1;
 end loop;
 return n;
end $$;
create function public.claim_journal_embedding() returns jsonb
language plpgsql security invoker set search_path='' as $$
declare candidate record;e public.journal_entries; b journal_internal.embedding_jobs;grant_id uuid;pieces jsonb;
begin
 if not coalesce((select enabled from journal_internal.embedding_control),false) then return null;end if;
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 for candidate in select j.user_id,j.day_key from journal_internal.embedding_jobs j
 join public.hwmt_backend_settings s using(user_id)
 where s.enabled and s.ai_consent_id is not null and s.ai_consent_version=1 and s.ai_consent_at<=now()
 and not exists(select 1 from journal_internal.account_deletions a where a.user_id=j.user_id)
 and not exists(select 1 from journal_internal.day_deletions d where d.user_id=j.user_id and d.day_key=j.day_key and (d.deleted or d.generation<>0))
 and j.state in ('pending','running')
 and j.next_attempt_at<=now() and (j.lease_until is null or j.lease_until<=now())
 order by j.next_attempt_at,j.updated_at,j.user_id,j.day_key limit 100 loop
  -- Same parent -> settings -> job lock order as writes/publication; never lock child before parent.
  select * into e from public.journal_entries where user_id=candidate.user_id and day_key=candidate.day_key for share skip locked;
  if not found then continue;end if;
  select ai_consent_id into grant_id from public.hwmt_backend_settings where user_id=e.user_id for share skip locked;
  if not found or not journal_internal.embedding_allowed(e.user_id,e.day_key,grant_id) then continue;end if;
  select * into b from journal_internal.embedding_jobs where user_id=e.user_id and day_key=e.day_key for update skip locked;
  if not found or b.state not in ('pending','running') or b.next_attempt_at>now() or b.lease_until>now() then continue;end if;
  if b.source_hash<>journal_internal.embedding_hash(e.payload) then
   perform journal_internal.enqueue_embedding(e.user_id,e.day_key,e.payload,e.revision);continue;
  end if;
  if b.attempts>=8 then
   update journal_internal.embedding_jobs set state='failed',error_code='retry_limit',lease=null,lease_until=null where user_id=b.user_id and day_key=b.day_key;continue;
  end if;
  insert into journal_internal.embedding_chunks(user_id,day_key,part,content)
   select e.user_id,e.day_key,p.part,p.content from journal_internal.embedding_parts(journal_internal.embedding_text(e.payload)) p
   on conflict(user_id,day_key,part) do nothing;
  select jsonb_agg(to_jsonb(x) order by part) into pieces from (
   select part,content from journal_internal.embedding_chunks where user_id=e.user_id and day_key=e.day_key and embedding is null order by part limit 8) x;
  if pieces is null then continue;end if;
  update journal_internal.embedding_jobs set state='running',lease=gen_random_uuid(),lease_until=now()+interval '90 seconds',
   consent_id=grant_id,attempts=attempts+1,source_revision=e.revision,updated_at=now()
   where user_id=e.user_id and day_key=e.day_key returning * into b;
  return jsonb_build_object('user_id',b.user_id,'day_key',b.day_key,'lease',b.lease,'source_hash',b.source_hash,'chunks',pieces);
 end loop;
 return null;
end $$;

-- Admission rechecked immediately before HTTP and under parent/consent locks at checkpoint.
create function public.journal_embedding_current(p_owner uuid,p_day date,p_lease uuid) returns boolean
language plpgsql security invoker set search_path='' as $$
declare e public.journal_entries;b journal_internal.embedding_jobs;grant_id uuid;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 if not coalesce((select enabled from journal_internal.embedding_control),false) then return false;end if;
 select * into e from public.journal_entries where user_id=p_owner and day_key=p_day for share;
 if not found then return false;end if;
 select ai_consent_id into grant_id from public.hwmt_backend_settings where user_id=p_owner for share;
 select * into b from journal_internal.embedding_jobs where user_id=p_owner and day_key=p_day for update;
 return coalesce(found and b.state='running' and b.lease=p_lease and b.lease_until>now()
 and b.source_hash=journal_internal.embedding_hash(e.payload) and b.consent_id=grant_id
 and journal_internal.embedding_allowed(p_owner,p_day,grant_id),false);
end $$;
create function public.finish_journal_embedding(p_owner uuid,p_day date,p_lease uuid,p_vectors jsonb) returns boolean
language plpgsql security invoker set search_path='' as $$
declare r jsonb;expected integer[];actual integer[];
begin
 if not public.journal_embedding_current(p_owner,p_day,p_lease) then return false;end if;
 if jsonb_typeof(p_vectors)<>'array' or jsonb_array_length(p_vectors) not between 1 and 8 then raise exception 'Invalid vectors';end if;
 select array_agg(part order by part) into expected from (select part from journal_internal.embedding_chunks
 where user_id=p_owner and day_key=p_day and embedding is null order by part limit 8) x;
 select array_agg((value->>'part')::integer order by (value->>'part')::integer) into actual from jsonb_array_elements(p_vectors);
 if actual is distinct from expected then raise exception 'Unexpected chunk set';end if;
 for r in select value from jsonb_array_elements(p_vectors) loop
  if jsonb_typeof(r->'embedding')<>'array' or jsonb_array_length(r->'embedding')<>1536 then raise exception 'Invalid dimensions';end if;
  update journal_internal.embedding_chunks set embedding=(r->'embedding')::text::extensions.vector(1536)
   where user_id=p_owner and day_key=p_day and part=(r->>'part')::integer;
 end loop;
 update journal_internal.embedding_jobs set state=case when exists(select 1 from journal_internal.embedding_chunks
 where user_id=p_owner and day_key=p_day and embedding is null) then 'pending' else 'complete' end,
 lease=null,lease_until=null,attempts=0,error_code=null,next_attempt_at=now(),updated_at=now() where user_id=p_owner and day_key=p_day;
 return true;
end $$;
create function public.fail_journal_embedding(p_owner uuid,p_day date,p_lease uuid,p_code text) returns void
language plpgsql security invoker set search_path='' as $$
begin
 update journal_internal.embedding_jobs set state=case when attempts>=8 then 'failed' else 'pending' end,
 error_code=case when p_code in ('provider_rate_limit','provider_auth','provider_http','provider_output','worker_failure') then p_code else 'worker_failure' end,
 next_attempt_at=now()+make_interval(secs => (least(3600,15*power(2,least(attempts,8))))::double precision),
 lease=null,lease_until=null,updated_at=now()
 where user_id=p_owner and day_key=p_day and lease=p_lease and state='running';
end $$;
create function public.retry_journal_embedding(p_owner uuid,p_day date) returns void
language sql security invoker set search_path='' as $$
 update journal_internal.embedding_jobs set state='pending',attempts=0,error_code=null,next_attempt_at=now()
 where user_id=p_owner and day_key=p_day and state='failed'
$$;
-- Default EXECUTE grants never expose private queues or the cross-account service API.
revoke all on function journal_internal.embedding_text(jsonb),journal_internal.embedding_hash(jsonb),journal_internal.embedding_parts(text),journal_internal.enqueue_embedding(uuid,date,jsonb,bigint),journal_internal.journal_embedding_event(),journal_internal.mark_embedding_save(),journal_internal.embedding_allowed(uuid,date,uuid) from public,anon,authenticated;
grant execute on function journal_internal.embedding_text(jsonb),journal_internal.embedding_hash(jsonb),journal_internal.embedding_parts(text),journal_internal.enqueue_embedding(uuid,date,jsonb,bigint),journal_internal.embedding_allowed(uuid,date,uuid) to service_role;
revoke all on function public.reconcile_journal_embeddings(),public.claim_journal_embedding(),public.journal_embedding_current(uuid,date,uuid),public.finish_journal_embedding(uuid,date,uuid,jsonb),public.fail_journal_embedding(uuid,date,uuid,text),public.retry_journal_embedding(uuid,date) from public,anon,authenticated;
grant execute on function public.reconcile_journal_embeddings(),public.claim_journal_embedding(),public.journal_embedding_current(uuid,date,uuid),public.finish_journal_embedding(uuid,date,uuid,jsonb),public.fail_journal_embedding(uuid,date,uuid,text),public.retry_journal_embedding(uuid,date) to service_role;
