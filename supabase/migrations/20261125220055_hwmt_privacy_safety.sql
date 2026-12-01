-- Narrow HWMT-only safety update. No journal/account erasure endpoints or journal/Storage/Auth writer changes.
-- Consent migration must already be present; future full deletion cutover must reuse these objects.
set local lock_timeout='10s';
set local statement_timeout='60s';
-- Refuse drift from the consent-aware functions independently verified on the target.
do $$ begin
 if (select md5(prosrc) from pg_proc where oid='public.claim_hwmt_backend(timestamptz)'::regprocedure) is distinct from 'e2ab42afd4828856f1537830cf96f008'
 or (select md5(prosrc) from pg_proc where oid='public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text)'::regprocedure) is distinct from '5ccf205389ab3cc006e90887cb8f71c2' then
  raise exception 'HWMT baseline changed; stop for reconciliation';
 end if;
end $$;
create table journal_internal.day_deletions (
 user_id uuid not null references auth.users(id), day_key date not null,
 generation bigint not null default 0 check(generation>=0), deleted boolean not null default true,
 request_id uuid not null, primary key(user_id,day_key), unique(user_id,request_id)
);
create table journal_internal.account_deletions (
 user_id uuid primary key, request_id uuid not null unique,
 requested_at timestamptz not null default now(), next_attempt_at timestamptz not null default now(),
 database_cleaned_at timestamptz, completed_at timestamptz
);
alter table journal_internal.day_deletions enable row level security;
alter table journal_internal.account_deletions enable row level security;
revoke all on journal_internal.day_deletions,journal_internal.account_deletions from public,anon,authenticated,service_role;
grant usage on schema journal_internal to service_role;
grant select on journal_internal.day_deletions,journal_internal.account_deletions to service_role;
alter table public.hwmt_backend_jobs add column deletion_generation bigint not null default 0 check(deletion_generation>=0);

-- Serialize metadata changes against short claim/check/save transactions; never hold a lock across HTTP.
create function journal_internal.hwmt_privacy_barrier() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 perform pg_advisory_xact_lock(hashtextextended('xjournal_privacy_writes',0));
 return null;
end $$;
revoke all on function journal_internal.hwmt_privacy_barrier() from public,anon,authenticated,service_role;
create trigger hwmt_privacy_barrier before insert or update or delete on journal_internal.day_deletions
 for each statement execute function journal_internal.hwmt_privacy_barrier();
create trigger hwmt_privacy_barrier before insert or update or delete on journal_internal.account_deletions
 for each statement execute function journal_internal.hwmt_privacy_barrier();

-- Row locking requires UPDATE privilege in PostgreSQL. Keep that privilege off the worker
-- role: this private, service-only helper can only lock existing owner/day sources.
create function journal_internal.hwmt_lock_sources(p_owner uuid,p_day date) returns void
language plpgsql security definer set search_path='' as $$
begin
 perform 1 from public.session_conversations s where s.user_id=p_owner and s.day_key=p_day for share;
end $$;
revoke all on function journal_internal.hwmt_lock_sources(uuid,date) from public,anon,authenticated;
grant execute on function journal_internal.hwmt_lock_sources(uuid,date) to service_role;

-- Legacy sources have no generation proof. Only untouched generation-zero days are eligible here.
create function public.hwmt_deletion_job_current(p_owner uuid,p_id text,p_lease uuid,p_generation bigint) returns boolean
language plpgsql security invoker set search_path='' as $$
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 return exists(select 1 from public.hwmt_backend_jobs j
  where j.user_id=p_owner and j.id=p_id and j.lease=p_lease and j.state='running' and j.lease_until>now()
  and j.deletion_generation=p_generation and p_generation=0
  and not exists(select 1 from journal_internal.account_deletions a where a.user_id=p_owner)
  and not exists(select 1 from journal_internal.day_deletions d where d.user_id=p_owner and d.day_key=j.day_key and (d.deleted or d.generation<>0))
  and exists(select 1 from public.hwmt_backend_sources x where x.user_id=p_owner and x.job_id=p_id)
  and not exists(select 1 from public.hwmt_backend_sources x left join public.session_conversations s
    on s.user_id=x.user_id and s.record_key=x.session_key where x.user_id=p_owner and x.job_id=p_id
    and (s.record_key is null or s.day_key<>j.day_key or s.revision<>x.source_revision or s.payload->>'state' not in ('ended','interrupted')))
  and coalesce((select f.revision from public.daily_findings f where f.user_id=p_owner and f.day_key=j.day_key),0)=j.finding_revision);
end $$;
revoke all on function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) from public,anon,authenticated;
grant execute on function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) to service_role;

create or replace function public.claim_hwmt_backend(p_now timestamptz default now()) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare cfg public.hwmt_backend_settings; d date; fingerprint text; j public.hwmt_backend_jobs; f public.daily_findings;
 rows jsonb; refs jsonb; due boolean; local_now timestamp;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 for cfg in select * from public.hwmt_backend_settings where enabled and ai_consent_version=1 and ai_consent_at<=p_now and not exists(select 1 from journal_internal.account_deletions a where a.user_id=hwmt_backend_settings.user_id) order by updated_at for update skip locked loop
  local_now:=p_now at time zone cfg.time_zone;
  for d in select distinct s.day_key from public.session_conversations s join public.journal_entries e on e.user_id=s.user_id and e.day_key=s.day_key
   where s.user_id=cfg.user_id and s.day_key>=cfg.first_day and s.day_key<=local_now::date
   and not exists(select 1 from journal_internal.day_deletions z where z.user_id=s.user_id and z.day_key=s.day_key and (z.deleted or z.generation<>0)) order by s.day_key loop
   -- Freeze selected sources before capturing payloads or changing findings/jobs.
   perform journal_internal.hwmt_lock_sources(cfg.user_id,d);
   if exists(select 1 from public.session_conversations where user_id=cfg.user_id and day_key=d and payload->>'state'='capturing') then continue;end if;
   if exists(select 1 from public.hwmt_backend_jobs where user_id=cfg.user_id and day_key=d and state='running' and lease_until>p_now) then continue;end if;
   -- Previously analyzed revisions are skipped. Corrections are held, never silently counted twice.
   if exists(select 1 from public.hwmt_backend_sources x join public.hwmt_backend_jobs b on b.user_id=x.user_id and b.id=x.job_id
      join public.session_conversations s on s.user_id=x.user_id and s.record_key=x.session_key
      where x.user_id=cfg.user_id and b.day_key=d and b.state='complete' and x.source_revision<>s.revision) then
    update public.hwmt_backend_jobs b set error_code='source_changed' where b.user_id=cfg.user_id and b.day_key=d and b.state='complete';
    update public.daily_findings target set payload=jsonb_set(jsonb_set(target.payload,'{hwmt,reviewRequired}','true'),'{hwmt,warning}',to_jsonb('Saved conversation changed; earlier findings are kept for review.'::text)),revision=target.revision+1,updated_at=now() where target.user_id=cfg.user_id and target.day_key=d and not coalesce((target.payload#>>'{hwmt,reviewRequired}')::boolean,false);
    continue;end if;
   -- An interrupted checkpoint is not final until organization acknowledges this exact
   -- revision after local recovery settles. Other days remain independently eligible.
   if exists(select 1 from public.session_conversations s
     where s.user_id=cfg.user_id and s.day_key=d and s.payload->>'state'='interrupted'
       and not exists(select 1 from public.session_contributions c
         where c.user_id=s.user_id and c.session_key=s.record_key and c.day_key=s.day_key
           and c.source_revision=s.revision)) then continue;end if;
   select coalesce(jsonb_agg(jsonb_build_object('key',s.record_key,'revision',s.revision,'payload',s.payload) order by (s.payload->>'startedAt')::numeric,s.record_key),'[]'::jsonb),
    coalesce(jsonb_agg(jsonb_build_object('key',s.record_key,'revision',s.revision) order by s.record_key),'[]'::jsonb)
    into rows,refs from public.session_conversations s where s.user_id=cfg.user_id and s.day_key=d and s.payload->>'state' in ('ended','interrupted')
    and s.payload->>'schemaVersion'='4' and not exists(select 1 from public.hwmt_backend_sources x join public.hwmt_backend_jobs b on b.user_id=x.user_id and b.id=x.job_id where x.user_id=s.user_id and x.session_key=s.record_key and b.state='complete');
   if jsonb_array_length(rows)=0 then continue;end if;
   select * into f from public.daily_findings where user_id=cfg.user_id and day_key=d;
   fingerprint:=cfg.user_id::text||d::text||refs::text;
   fingerprint:=md5(fingerprint)||md5('hwmt-backend:'||fingerprint);
   select * into j from public.hwmt_backend_jobs where user_id=cfg.user_id and id=fingerprint;
   if found and j.deletion_generation<>0 then continue;end if;
   if found and j.state in ('failed','running') and j.attempts>=5 and j.lease_until<=p_now then
    update public.hwmt_backend_jobs set state='held',error_code='retry_limit' where user_id=cfg.user_id and id=fingerprint;
    continue;end if;
   if found and (j.state in ('complete','held') or j.lease_until>p_now or (j.state='failed' and j.attempts>=5)) then continue;end if;
   -- Local pending/held/prior findings require deliberate handover, not overwriting either source.
   if f.payload#>'{hwmt,pending}' is not null or coalesce((f.payload#>>'{hwmt,reviewRequired}')::boolean,false)
     or (jsonb_array_length(coalesce(f.payload#>'{hwmt,batches}','[]'))>0 and not exists(select 1 from public.hwmt_backend_jobs where user_id=cfg.user_id and day_key=d and state='complete')) then
    insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision,error_code)
    values(cfg.user_id,d,fingerprint,'held',gen_random_uuid(),p_now,coalesce(f.revision,0),'local_handover_required') on conflict do nothing;
    continue;end if;
   insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision,ai_consent_id)
    values(cfg.user_id,d,fingerprint,'running',gen_random_uuid(),p_now+interval '3 minutes',coalesce(f.revision,0),cfg.ai_consent_id)
    on conflict(user_id,id) do update set state='running',lease=gen_random_uuid(),lease_until=p_now+interval '3 minutes',attempts=case when public.hwmt_backend_jobs.state='waiting' then 1 else public.hwmt_backend_jobs.attempts+1 end,finding_revision=coalesce(f.revision,0),ai_consent_id=cfg.ai_consent_id,error_code=null returning * into j;
   insert into public.hwmt_backend_sources select cfg.user_id,j.id,x->>'key',(x->>'revision')::bigint from jsonb_array_elements(refs) x on conflict do nothing;
   due:=d<local_now::date or extract(hour from local_now)*60+extract(minute from local_now)>=cfg.minute_of_day;
   return jsonb_build_object('job',to_jsonb(j),'settings',to_jsonb(cfg),'sessions',rows,'finding',f.payload,'due',due);
  end loop;
 end loop;
 return null;
end $$;
revoke all on function public.claim_hwmt_backend(timestamptz) from public,anon,authenticated;
grant execute on function public.claim_hwmt_backend(timestamptz) to service_role;

-- Waiting for the selected clock is not a provider failure. Recheck on the next cron tick.
create or replace function public.finish_hwmt_backend(p_owner uuid,p_id text,p_lease uuid,p_state text,p_payload jsonb default null,p_error text default null) returns boolean
language plpgsql security invoker set search_path='' as $$
declare j public.hwmt_backend_jobs; cfg public.hwmt_backend_settings; f public.daily_findings;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into cfg from public.hwmt_backend_settings where user_id=p_owner for update;
 select * into j from public.hwmt_backend_jobs where user_id=p_owner and id=p_id for update;
 if j.id is null or j.lease<>p_lease or j.state<>'running' or j.lease_until<=now() then return false;end if;
 perform journal_internal.hwmt_lock_sources(p_owner,j.day_key);
 if not public.hwmt_deletion_job_current(p_owner,p_id,p_lease,j.deletion_generation) then
  update public.hwmt_backend_jobs set state='held',error_code='deletion_or_stale_source',lease_until=now() where user_id=p_owner and id=p_id;
  return false;
 end if;
 if j.ai_consent_id is null or j.ai_consent_id is distinct from cfg.ai_consent_id or not cfg.enabled or cfg.ai_consent_version is distinct from 1 or cfg.ai_consent_at is null or cfg.ai_consent_at>now() then update public.hwmt_backend_jobs set state='waiting',error_code='permission_required',lease_until=now()+interval '1 minute' where user_id=p_owner and id=p_id;return false;end if;
 if p_state not in ('waiting','failed','held','complete') then raise exception 'Invalid job state';end if;
 if p_state='complete' then
  if exists(select 1 from public.hwmt_backend_sources x join public.session_conversations s on s.user_id=x.user_id and s.record_key=x.session_key where x.user_id=p_owner and x.job_id=p_id and (x.source_revision<>s.revision or s.payload->>'state'='capturing'))
  then update public.hwmt_backend_jobs set state='held',error_code='source_changed' where user_id=p_owner and id=p_id;return false;end if;
  -- Recheck readiness at commit too, including leases issued before this migration.
  if exists(select 1 from public.hwmt_backend_sources x join public.session_conversations s
    on s.user_id=x.user_id and s.record_key=x.session_key
    where x.user_id=p_owner and x.job_id=p_id and s.payload->>'state'='interrupted'
      and not exists(select 1 from public.session_contributions c where c.user_id=s.user_id
        and c.session_key=s.record_key and c.day_key=s.day_key and c.source_revision=s.revision)) then
   update public.hwmt_backend_jobs set state='waiting',error_code='recovery_pending',lease_until=now()
     where user_id=p_owner and id=p_id;
   return false;
  end if;
  select * into f from public.daily_findings where user_id=p_owner and day_key=j.day_key for update;
  if coalesce(f.revision,0)<>j.finding_revision then update public.hwmt_backend_jobs set state='held',error_code='finding_changed' where user_id=p_owner and id=p_id;return false;end if;
  if p_payload is null or lower(p_payload#>>'{hwmt,owner}') is distinct from 'account:'||p_owner::text or not exists(select 1 from jsonb_array_elements(p_payload#>'{hwmt,batches}') b where b->>'id'=p_id)
   then raise exception 'Invalid result owner or identity';end if;
  insert into public.daily_findings(user_id,record_key,day_key,payload,revision) values(p_owner,j.day_key::text,j.day_key,p_payload,coalesce(f.revision,0)+1)
   on conflict(user_id,record_key) do update set payload=excluded.payload,revision=excluded.revision,updated_at=now();
 end if;
 update public.hwmt_backend_jobs set state=p_state,error_code=p_error,lease_until=case when p_state='waiting' then now() else now()+interval '5 minutes' end,
  completed_at=case when p_state='complete' then now() else null end where user_id=p_owner and id=p_id;
 return true;
end $$;
revoke all on function public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text) from public,anon,authenticated;
grant execute on function public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text) to service_role;
