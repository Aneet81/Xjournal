-- Reviewed candidate only. Separate explicit approval is required before production application.
-- Additive job metadata; no original sources or earlier findings are rewritten.
begin;
do $$begin
 if md5(pg_get_functiondef('public.claim_hwmt_backend(timestamptz)'::regprocedure))<>'8f88f76b6627cb53e6db2b120b6c1acf'
 or md5(pg_get_functiondef('public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text)'::regprocedure))<>'1fd09673bc6caac2a7e17870161a8082'
 then raise exception 'HWMT baseline changed; review before applying';end if;
end$$;
alter table public.hwmt_backend_jobs add column last_claimed_at timestamptz,
 add column progress jsonb check(progress is null or jsonb_typeof(progress)='object');
CREATE OR REPLACE FUNCTION public.claim_hwmt_backend(p_now timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare cfg public.hwmt_backend_settings; d date; fingerprint text; j public.hwmt_backend_jobs; f public.daily_findings;
 rows jsonb; refs jsonb; typed_rows jsonb; typed_refs jsonb; resumed public.hwmt_backend_jobs; due boolean; local_now timestamp;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 for cfg in select * from public.hwmt_backend_settings where enabled and ai_consent_version=1 and ai_consent_at<=p_now and not exists(select 1 from journal_internal.account_deletions a where a.user_id=hwmt_backend_settings.user_id) order by coalesce((select max(coalesce(attempt.last_claimed_at,attempt.created_at)) from public.hwmt_backend_jobs attempt where attempt.user_id=hwmt_backend_settings.user_id),'-infinity'::timestamptz),updated_at,user_id for update skip locked loop
  local_now:=p_now at time zone cfg.time_zone;
  for d in select e.day_key from public.journal_entries e
   where e.user_id=cfg.user_id and e.day_key>=cfg.first_day and e.day_key<=local_now::date
   and (jsonb_array_length(coalesce(e.payload->'typedSources','[]'::jsonb))>0 or exists(select 1 from public.session_conversations s where s.user_id=e.user_id and s.day_key=e.day_key))
   and not exists(select 1 from journal_internal.day_deletions z where z.user_id=e.user_id and z.day_key=e.day_key and (z.deleted or z.generation<>0)) order by e.day_key loop
   -- Freeze selected sources before capturing payloads or changing findings/jobs.
   perform journal_internal.hwmt_lock_sources(cfg.user_id,d);
   perform 1 from public.journal_entries where user_id=cfg.user_id and day_key=d for share;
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
   -- Resume a frozen cohort before considering later uploads. Held partial work stays held.
   select * into resumed from public.hwmt_backend_jobs
    where user_id=cfg.user_id and day_key=d and progress is not null and state<>'complete'
    order by created_at,id limit 1 for update;
   if found then
    if resumed.state='held' or resumed.lease_until>p_now then continue;end if;
    if resumed.state in ('failed','running') and resumed.attempts>=5 then
     update public.hwmt_backend_jobs set state='held',error_code='retry_limit' where user_id=cfg.user_id and id=resumed.id;continue;
    end if;
    update public.hwmt_backend_jobs set state='running',lease=gen_random_uuid(),lease_until=p_now+interval '3 minutes',
      attempts=case when state='waiting' then 1 else attempts+1 end,ai_consent_id=cfg.ai_consent_id,
      last_claimed_at=p_now,error_code=null
      where user_id=cfg.user_id and id=resumed.id returning * into j;
    if not public.hwmt_deletion_job_current(cfg.user_id,j.id,j.lease,j.deletion_generation) then
     update public.hwmt_backend_jobs set state='held',error_code='continuation_source_changed',lease_until=p_now
      where user_id=cfg.user_id and id=j.id;continue;
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('key',s.record_key,'revision',s.revision,'payload',s.payload)
      order by (s.payload->>'startedAt')::numeric,s.record_key),'[]'::jsonb)
     into rows from public.hwmt_backend_sources x join public.session_conversations s
       on s.user_id=x.user_id and s.record_key=x.session_key
       where x.user_id=cfg.user_id and x.job_id=j.id;
    select coalesce(jsonb_agg(t.item order by t.ordinality),'[]'::jsonb)
     into typed_rows from public.journal_entries e
       cross join lateral jsonb_array_elements(coalesce(e.payload->'typedSources','[]'::jsonb)) with ordinality t(item,ordinality)
       where e.user_id=cfg.user_id and e.day_key=d and j.typed_source_refs @> jsonb_build_array(jsonb_build_object('id',t.item->>'id'));
    select * into f from public.daily_findings where user_id=cfg.user_id and day_key=d;
    return jsonb_build_object('job',to_jsonb(j),'settings',to_jsonb(cfg),'sessions',rows,'typedJournal',typed_rows,'finding',f.payload,'due',true);
   end if;
   select coalesce(jsonb_agg(jsonb_build_object('key',s.record_key,'revision',s.revision,'payload',s.payload) order by (s.payload->>'startedAt')::numeric,s.record_key),'[]'::jsonb),
    coalesce(jsonb_agg(jsonb_build_object('key',s.record_key,'revision',s.revision) order by s.record_key),'[]'::jsonb)
    into rows,refs from public.session_conversations s where s.user_id=cfg.user_id and s.day_key=d and s.payload->>'state' in ('ended','interrupted')
    and s.payload->>'schemaVersion'='4' and not exists(select 1 from public.hwmt_backend_sources x join public.hwmt_backend_jobs b on b.user_id=x.user_id and b.id=x.job_id where x.user_id=s.user_id and x.session_key=s.record_key and b.state='complete');
   select coalesce(jsonb_agg(t.item order by t.ordinality),'[]'::jsonb),
      coalesce(jsonb_agg(jsonb_build_object('id',t.item->>'id','hash',encode(sha256(convert_to(t.item::text,'UTF8')),'hex')) order by t.ordinality),'[]'::jsonb)
    into typed_rows,typed_refs from public.journal_entries e
    cross join lateral jsonb_array_elements(coalesce(e.payload->'typedSources','[]'::jsonb)) with ordinality t(item,ordinality)
    where e.user_id=cfg.user_id and e.day_key=d and not exists(
      select 1 from public.hwmt_backend_jobs done where done.user_id=cfg.user_id and done.day_key=d and done.state='complete'
        and done.typed_source_refs @> jsonb_build_array(jsonb_build_object('id',t.item->>'id')));
   if jsonb_array_length(rows)=0 and jsonb_array_length(typed_rows)=0 then continue;end if;
   select * into f from public.daily_findings where user_id=cfg.user_id and day_key=d;
   fingerprint:=cfg.user_id::text||d::text||refs::text||case when jsonb_array_length(typed_refs)>0 then typed_refs::text else '' end;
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
   insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision,ai_consent_id,typed_source_refs,last_claimed_at)
    values(cfg.user_id,d,fingerprint,'running',gen_random_uuid(),p_now+interval '3 minutes',coalesce(f.revision,0),cfg.ai_consent_id,typed_refs,p_now)
    on conflict(user_id,id) do update set last_claimed_at=p_now,state='running',lease=gen_random_uuid(),lease_until=p_now+interval '3 minutes',attempts=case when public.hwmt_backend_jobs.state='waiting' then 1 else public.hwmt_backend_jobs.attempts+1 end,finding_revision=coalesce(f.revision,0),ai_consent_id=cfg.ai_consent_id,error_code=null returning * into j;
   insert into public.hwmt_backend_sources select cfg.user_id,j.id,x->>'key',(x->>'revision')::bigint from jsonb_array_elements(refs) x on conflict do nothing;
   due:=d<local_now::date or extract(hour from local_now)*60+extract(minute from local_now)>=cfg.minute_of_day;
   return jsonb_build_object('job',to_jsonb(j),'settings',to_jsonb(cfg),'sessions',rows,'typedJournal',typed_rows,'finding',f.payload,'due',due);
  end loop;
 end loop;
 return null;
end $function$
;
create function public.checkpoint_hwmt_backend(p_owner uuid,p_id text,p_lease uuid,p_expected_part integer,p_progress jsonb)
returns boolean language plpgsql security invoker set search_path='' as $function$
declare j public.hwmt_backend_jobs; cfg public.hwmt_backend_settings; idx integer; old_batches jsonb;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into cfg from public.hwmt_backend_settings where user_id=p_owner for update;
 select * into j from public.hwmt_backend_jobs where user_id=p_owner and id=p_id for update;
 if j.id is null or j.lease<>p_lease or j.state<>'running' or j.lease_until<=now() then return false;end if;
 perform journal_internal.hwmt_lock_sources(p_owner,j.day_key);
 perform 1 from public.journal_entries where user_id=p_owner and day_key=j.day_key for share;
 if not public.hwmt_deletion_job_current(p_owner,p_id,p_lease,j.deletion_generation) then return false;end if;
 if not cfg.enabled or cfg.ai_consent_version is distinct from 1 or cfg.ai_consent_at is null or cfg.ai_consent_at>now()
   or j.ai_consent_id is null or j.ai_consent_id is distinct from cfg.ai_consent_id then return false;end if;
 if jsonb_typeof(p_progress) is distinct from 'object'
   or p_progress->>'version' is distinct from '1'
   or coalesce(p_progress->>'planHash','') !~ '^[0-9a-f]{64}$'
   or jsonb_typeof(p_progress->'nextPart') is distinct from 'number'
   or jsonb_typeof(p_progress->'totalParts') is distinct from 'number'
   or p_expected_part is null or p_expected_part<0
   or (p_progress->>'nextPart')::int<>p_expected_part+1
   or (p_progress->>'totalParts')::int<2 or (p_progress->>'totalParts')::int>10000
   or (p_progress->>'nextPart')::int >= (p_progress->>'totalParts')::int
   or p_progress#>>'{payload,hwmt,version}' is distinct from '1'
   or lower(coalesce(p_progress#>>'{payload,hwmt,owner}','')) is distinct from 'account:'||p_owner::text
   or jsonb_typeof(p_progress#>'{payload,hwmt,batches}') is distinct from 'array' then
  raise exception 'Invalid continuation checkpoint' using errcode='22023';end if;
 if coalesce((j.progress->>'nextPart')::int,0)<>p_expected_part then return false;end if;
 if j.progress is not null and (j.progress->>'planHash' is distinct from p_progress->>'planHash'
    or j.progress->>'totalParts' is distinct from p_progress->>'totalParts') then
  raise exception 'Continuation plan changed' using errcode='40001';end if;
 old_batches:=coalesce(j.progress#>'{payload,hwmt,batches}',
   (select payload#>'{hwmt,batches}' from public.daily_findings where user_id=p_owner and day_key=j.day_key),'[]'::jsonb);
 if jsonb_array_length(p_progress#>'{payload,hwmt,batches}')<>jsonb_array_length(old_batches)+1 then
  raise exception 'Consecutive continuation piece required';end if;
 for idx in 0..jsonb_array_length(old_batches)-1 loop
  if p_progress#>array['payload','hwmt','batches',idx::text] is distinct from old_batches->idx then
   raise exception 'Retain completed continuation pieces';end if;
 end loop;
 if p_progress#>>array['payload','hwmt','batches',(jsonb_array_length(old_batches))::text,'chainID'] is distinct from p_id then
  raise exception 'Continuation belongs to another job';end if;
 update public.hwmt_backend_jobs set progress=p_progress,state='waiting',lease_until=now(),error_code=null
  where user_id=p_owner and id=p_id;
 return true;
end $function$;
revoke all on function public.checkpoint_hwmt_backend(uuid,text,uuid,integer,jsonb) from public,anon,authenticated;
grant execute on function public.checkpoint_hwmt_backend(uuid,text,uuid,integer,jsonb) to service_role;

CREATE OR REPLACE FUNCTION public.finish_hwmt_backend(p_owner uuid, p_id text, p_lease uuid, p_state text, p_payload jsonb DEFAULT NULL::jsonb, p_error text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare j public.hwmt_backend_jobs; cfg public.hwmt_backend_settings; f public.daily_findings; piece jsonb; idx integer;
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
  if j.progress is not null then
   if (j.progress->>'nextPart')::int<>(j.progress->>'totalParts')::int-1 then raise exception 'Continuation incomplete';end if;
   for idx in 0..jsonb_array_length(j.progress#>'{payload,hwmt,batches}')-1 loop
    if p_payload#>array['hwmt','batches',idx::text] is distinct from j.progress#>array['payload','hwmt','batches',idx::text] then
     raise exception 'Retain completed continuation pieces';end if;
   end loop;
  end if;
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
 update public.hwmt_backend_jobs set progress=case when p_state='complete' then null else progress end,state=p_state,error_code=p_error,lease_until=case when p_state='waiting' then now() else now()+interval '5 minutes' end,
  completed_at=case when p_state='complete' then now() else null end where user_id=p_owner and id=p_id;
 return true;
end $function$
;
notify pgrst,'reload schema';
commit;

