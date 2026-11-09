-- Waiting for the selected clock is not a provider failure. Recheck on the next cron tick.
create or replace function public.finish_hwmt_backend(p_owner uuid,p_id text,p_lease uuid,p_state text,p_payload jsonb default null,p_error text default null) returns boolean
language plpgsql security invoker set search_path='' as $$
declare j public.hwmt_backend_jobs; cfg public.hwmt_backend_settings; f public.daily_findings;
begin
 select * into cfg from public.hwmt_backend_settings where user_id=p_owner for update;
 select * into j from public.hwmt_backend_jobs where user_id=p_owner and id=p_id for update;
 if j.id is null or j.lease<>p_lease or j.state<>'running' then return false;end if;
 if not cfg.enabled then update public.hwmt_backend_jobs set state='waiting',lease_until=now()+interval '1 minute' where user_id=p_owner and id=p_id;return false;end if;
 if p_state not in ('waiting','failed','held','complete') then raise exception 'Invalid job state';end if;
 if p_state='complete' then
  if exists(select 1 from public.hwmt_backend_sources x join public.session_conversations s on s.user_id=x.user_id and s.record_key=x.session_key where x.user_id=p_owner and x.job_id=p_id and (x.source_revision<>s.revision or s.payload->>'state'='capturing'))
  then update public.hwmt_backend_jobs set state='held',error_code='source_changed' where user_id=p_owner and id=p_id;return false;end if;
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
