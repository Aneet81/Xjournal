-- Local candidate only. Default-deny server AI sharing; preserve all journals, findings and jobs.
alter table public.hwmt_backend_settings
 add column ai_consent_version integer,
 add column ai_consent_at timestamptz,
 add column ai_consent_id uuid,
 add constraint hwmt_ai_consent_shape check ((ai_consent_version is null and ai_consent_at is null and ai_consent_id is null)
   or (ai_consent_version is not null and ai_consent_version=1 and ai_consent_at is not null and ai_consent_id is not null));

alter table public.hwmt_backend_jobs add column ai_consent_id uuid;

-- Existing owner-scoped schedule is the parent; no artificial child or additional content copy.
create function public.set_hwmt_schedule_consent(p_enabled boolean,p_minute integer,p_zone text,p_threshold integer,p_consent_version integer default null) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare r public.hwmt_backend_settings;
begin
 if auth.uid() is null or not public.is_journal_owner() then raise exception 'Owner required' using errcode='42501';end if;
 if p_enabled is null then raise exception 'Invalid permission' using errcode='22023';end if;
 -- Withdrawal must not depend on a clock/threshold/time-zone or on creating a schedule.
 if not p_enabled then
  update public.hwmt_backend_settings set enabled=false,ai_consent_version=null,ai_consent_at=null,ai_consent_id=null,updated_at=now()
   where user_id=auth.uid() returning * into r;
  if found then return to_jsonb(r);end if;
  return jsonb_build_object('enabled',false,'managed',true,'minute_of_day',0,'time_zone','UTC','word_threshold',1200,'first_day',(now() at time zone 'UTC')::date);
 end if;
 if p_enabled and p_consent_version is distinct from 1 then raise exception 'Explicit AI sharing permission required' using errcode='42501';end if;
 perform public.set_hwmt_schedule(p_enabled,p_minute,p_zone,p_threshold);
 update public.hwmt_backend_settings set ai_consent_version=case when p_enabled then 1 else null end,
 ai_consent_at=case when p_enabled then coalesce(ai_consent_at,now()) else null end,
 ai_consent_id=case when p_enabled then coalesce(ai_consent_id,gen_random_uuid()) else null end,updated_at=now()
 where user_id=auth.uid() returning * into r;
 if not found then raise exception 'Owner required' using errcode='42501';end if;
 return to_jsonb(r);
end $$;
revoke all on function public.set_hwmt_schedule_consent(boolean,integer,text,integer,integer) from public,anon;
grant execute on function public.set_hwmt_schedule_consent(boolean,integer,text,integer,integer) to authenticated;

-- Service-only last-moment check; never accept a caller-selected owner from the phone.
create function public.hwmt_ai_sharing_allowed(p_owner uuid,p_consent_id uuid) returns boolean
language sql stable security invoker set search_path='' as $$
 select exists(select 1 from public.hwmt_backend_settings where user_id=p_owner and enabled
 and ai_consent_version=1 and ai_consent_at<=now() and ai_consent_id=p_consent_id)
$$;
revoke all on function public.hwmt_ai_sharing_allowed(uuid,uuid) from public,anon,authenticated;
grant execute on function public.hwmt_ai_sharing_allowed(uuid,uuid) to service_role;

create or replace function public.claim_hwmt_backend(p_now timestamptz default now()) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare cfg public.hwmt_backend_settings; d date; fingerprint text; j public.hwmt_backend_jobs; f public.daily_findings;
 rows jsonb; refs jsonb; due boolean; local_now timestamp;
begin
 for cfg in select * from public.hwmt_backend_settings where enabled and ai_consent_version=1 and ai_consent_at<=p_now order by updated_at for update skip locked loop
  local_now:=p_now at time zone cfg.time_zone;
  for d in select distinct s.day_key from public.session_conversations s join public.journal_entries e on e.user_id=s.user_id and e.day_key=s.day_key
   where s.user_id=cfg.user_id and s.day_key>=cfg.first_day and s.day_key<=local_now::date order by s.day_key loop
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
 select * into cfg from public.hwmt_backend_settings where user_id=p_owner for update;
 select * into j from public.hwmt_backend_jobs where user_id=p_owner and id=p_id for update;
 if j.id is null or j.lease<>p_lease or j.state<>'running' then return false;end if;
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
