-- Reviewed production candidate. Apply only after explicit owner approval and compatible client installation.
-- Extends the deployed consent/deletion-aware runner; it does not backfill or delete journal history.
-- Legacy-only installations lack these privacy dependencies and must stop rather than lose protections.
begin;
do $$ begin
 if to_regclass('journal_internal.account_deletions') is null or to_regclass('journal_internal.day_deletions') is null
    or to_regprocedure('public.hwmt_deletion_job_current(uuid,text,uuid,bigint)') is null then
   raise exception 'Deploy and verify the existing HWMT privacy baseline first';
 end if;
 if md5(pg_get_functiondef('public.claim_hwmt_backend(timestamp with time zone)'::regprocedure)) <> 'a7e98f3a8d0a8fa37054447a20c5743b' then raise exception 'HWMT function baseline changed; review before applying'; end if;
 if md5(pg_get_functiondef('public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text)'::regprocedure)) <> '1fd09673bc6caac2a7e17870161a8082' then raise exception 'HWMT function baseline changed; review before applying'; end if;
 if md5(pg_get_functiondef('public.hwmt_deletion_job_current(uuid,text,uuid,bigint)'::regprocedure)) <> '47925431ac59e4e04c10f4bcbbdac8d4' then raise exception 'HWMT function baseline changed; review before applying'; end if;
end $$;

alter table public.hwmt_backend_jobs add column typed_source_refs jsonb not null default '[]'::jsonb
 check(jsonb_typeof(typed_source_refs)='array');

create function public.preserve_original_typed_sources() returns trigger
language plpgsql security invoker set search_path='' as $$
declare item jsonb; idx integer; total bigint; unique_ids bigint;
begin
 if new.payload ? 'typedSources' then
  if jsonb_typeof(new.payload->'typedSources') is distinct from 'array' then raise exception 'Invalid typed journal sources' using errcode='23514'; end if;
  for item in select value from jsonb_array_elements(new.payload->'typedSources') loop
   if jsonb_typeof(item) is distinct from 'object' or jsonb_typeof(item->'id') is distinct from 'string'
      or jsonb_typeof(item->'text') is distinct from 'string' or btrim(item->>'text')=''
      or jsonb_typeof(item->'createdAt') is distinct from 'number'
      or not(item ?& array['id','text','createdAt']) or (item-array['id','text','createdAt'])<>'{}'::jsonb then
     raise exception 'Invalid typed journal source' using errcode='23514';
   end if;
   perform (item->>'id')::uuid;
  end loop;
  select count(*),count(distinct lower(value->>'id')) into total,unique_ids from jsonb_array_elements(new.payload->'typedSources');
  if total<>unique_ids then raise exception 'Duplicate typed journal source' using errcode='23514'; end if;
 end if;
 if tg_op='UPDATE' and old.payload ? 'typedSources' then
  if jsonb_array_length(coalesce(new.payload->'typedSources','[]'::jsonb))<jsonb_array_length(old.payload->'typedSources') then
    raise exception 'Retain original typed journal sources' using errcode='23514';
  end if;
  for idx in 0..jsonb_array_length(old.payload->'typedSources')-1 loop
   if new.payload->'typedSources'->idx is distinct from old.payload->'typedSources'->idx then
    raise exception 'Original typed journal sources are immutable; append corrections' using errcode='23514';
   end if;
  end loop;
 end if;
 return new;
end $$;
revoke all on function public.preserve_original_typed_sources() from public,anon,authenticated;
create trigger preserve_original_typed_sources before insert or update on public.journal_entries
 for each row execute function public.preserve_original_typed_sources();

create function public.hwmt_typed_refs_current(p_owner uuid,p_day date,p_refs jsonb) returns boolean
language sql security invoker set search_path='' as $$
 select jsonb_typeof(p_refs)='array' and not exists(
   select 1 from jsonb_array_elements(p_refs) ref where not exists(
     select 1 from public.journal_entries e cross join lateral jsonb_array_elements(coalesce(e.payload->'typedSources','[]'::jsonb)) src
     where e.user_id=p_owner and e.day_key=p_day and src->>'id'=ref->>'id'
       and encode(sha256(convert_to(src::text,'UTF8')),'hex')=ref->>'hash'))
$$;
revoke all on function public.hwmt_typed_refs_current(uuid,date,jsonb) from public,anon,authenticated;
grant execute on function public.hwmt_typed_refs_current(uuid,date,jsonb) to service_role;

CREATE OR REPLACE FUNCTION public.claim_hwmt_backend(p_now timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare cfg public.hwmt_backend_settings; d date; fingerprint text; j public.hwmt_backend_jobs; f public.daily_findings;
 rows jsonb; refs jsonb; typed_rows jsonb; typed_refs jsonb; due boolean; local_now timestamp;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 for cfg in select * from public.hwmt_backend_settings where enabled and ai_consent_version=1 and ai_consent_at<=p_now and not exists(select 1 from journal_internal.account_deletions a where a.user_id=hwmt_backend_settings.user_id) order by updated_at for update skip locked loop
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
   insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision,ai_consent_id,typed_source_refs)
    values(cfg.user_id,d,fingerprint,'running',gen_random_uuid(),p_now+interval '3 minutes',coalesce(f.revision,0),cfg.ai_consent_id,typed_refs)
    on conflict(user_id,id) do update set state='running',lease=gen_random_uuid(),lease_until=p_now+interval '3 minutes',attempts=case when public.hwmt_backend_jobs.state='waiting' then 1 else public.hwmt_backend_jobs.attempts+1 end,finding_revision=coalesce(f.revision,0),ai_consent_id=cfg.ai_consent_id,error_code=null returning * into j;
   insert into public.hwmt_backend_sources select cfg.user_id,j.id,x->>'key',(x->>'revision')::bigint from jsonb_array_elements(refs) x on conflict do nothing;
   due:=d<local_now::date or extract(hour from local_now)*60+extract(minute from local_now)>=cfg.minute_of_day;
   return jsonb_build_object('job',to_jsonb(j),'settings',to_jsonb(cfg),'sessions',rows,'typedJournal',typed_rows,'finding',f.payload,'due',due);
  end loop;
 end loop;
 return null;
end $function$
;
CREATE OR REPLACE FUNCTION public.hwmt_deletion_job_current(p_owner uuid, p_id text, p_lease uuid, p_generation bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 return exists(select 1 from public.hwmt_backend_jobs j
  where j.user_id=p_owner and j.id=p_id and j.lease=p_lease and j.state='running' and j.lease_until>now()
  and j.deletion_generation=p_generation and p_generation=0
  and not exists(select 1 from journal_internal.account_deletions a where a.user_id=p_owner)
  and not exists(select 1 from journal_internal.day_deletions d where d.user_id=p_owner and d.day_key=j.day_key and (d.deleted or d.generation<>0))
  and (exists(select 1 from public.hwmt_backend_sources x where x.user_id=p_owner and x.job_id=p_id) or jsonb_array_length(j.typed_source_refs)>0)
  and public.hwmt_typed_refs_current(p_owner,j.day_key,j.typed_source_refs)
  and not exists(select 1 from public.hwmt_backend_sources x left join public.session_conversations s
    on s.user_id=x.user_id and s.record_key=x.session_key where x.user_id=p_owner and x.job_id=p_id
    and (s.record_key is null or s.day_key<>j.day_key or s.revision<>x.source_revision or s.payload->>'state' not in ('ended','interrupted')))
  and coalesce((select f.revision from public.daily_findings f where f.user_id=p_owner and f.day_key=j.day_key),0)=j.finding_revision);
end $function$
;
CREATE OR REPLACE FUNCTION public.finish_hwmt_backend(p_owner uuid, p_id text, p_lease uuid, p_state text, p_payload jsonb DEFAULT NULL::jsonb, p_error text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
end $function$
;
commit;
