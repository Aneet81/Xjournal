grant select on public.session_conversations,public.journal_entries,public.daily_findings to service_role;
grant insert,update on public.daily_findings to service_role;
-- Deployment status: docs/HWMT_BACKEND.md. Secret and cron activation are separate steps.
create table public.hwmt_backend_settings (
 user_id uuid primary key references auth.users(id),
 enabled boolean not null default false, managed boolean not null default true,
 minute_of_day integer not null check(minute_of_day between 0 and 1439),
 time_zone text not null, word_threshold integer not null check(word_threshold between 1200 and 20000),
 first_day date not null, updated_at timestamptz not null default now()
);
create table public.hwmt_backend_jobs (
 user_id uuid not null references auth.users(id), day_key date not null,
 id text not null check(length(id)=64), state text not null check(state in ('running','waiting','failed','held','complete')),
 lease uuid not null, lease_until timestamptz not null, attempts integer not null default 1,
 finding_revision bigint not null, error_code text, created_at timestamptz not null default now(),
 completed_at timestamptz, primary key(user_id,id),
 foreign key(user_id,day_key) references public.journal_entries(user_id,day_key)
);
create table public.hwmt_backend_sources (
 user_id uuid not null, job_id text not null, session_key text not null, source_revision bigint not null,
 primary key(user_id,job_id,session_key),
 foreign key(user_id,job_id) references public.hwmt_backend_jobs(user_id,id),
 foreign key(user_id,session_key) references public.session_conversations(user_id,record_key)
);
alter table public.hwmt_backend_settings enable row level security;
alter table public.hwmt_backend_jobs enable row level security;
alter table public.hwmt_backend_sources enable row level security;
revoke all on public.hwmt_backend_settings,public.hwmt_backend_jobs,public.hwmt_backend_sources from public,anon,authenticated;
grant select,insert,update on public.hwmt_backend_settings to authenticated;
grant select on public.hwmt_backend_jobs,public.hwmt_backend_sources to authenticated;
grant all on public.hwmt_backend_settings,public.hwmt_backend_jobs,public.hwmt_backend_sources to service_role;
create policy own_schedule_read on public.hwmt_backend_settings for select to authenticated using(user_id=(select auth.uid()) and public.is_journal_owner());
create policy own_schedule_insert on public.hwmt_backend_settings for insert to authenticated with check(user_id=(select auth.uid()) and public.is_journal_owner());
create policy own_schedule_update on public.hwmt_backend_settings for update to authenticated using(user_id=(select auth.uid()) and public.is_journal_owner()) with check(user_id=(select auth.uid()) and public.is_journal_owner());
create policy own_jobs_read on public.hwmt_backend_jobs for select to authenticated using(user_id=(select auth.uid()) and public.is_journal_owner());
create policy own_sources_read on public.hwmt_backend_sources for select to authenticated using(user_id=(select auth.uid()) and public.is_journal_owner());
create function public.set_hwmt_schedule(p_enabled boolean,p_minute integer,p_zone text,p_threshold integer) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare r public.hwmt_backend_settings;
begin
 if auth.uid() is null or not public.is_journal_owner() then raise exception 'Owner required' using errcode='42501';end if;
 if p_minute not between 0 and 1439 or p_threshold not between 1200 and 20000
 or not exists(select 1 from pg_timezone_names where name=p_zone) then raise exception 'Invalid schedule' using errcode='22023';end if;
 insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day)
 values(auth.uid(),p_enabled,p_minute,p_zone,p_threshold,(now() at time zone p_zone)::date)
 on conflict(user_id) do update set enabled=excluded.enabled,managed=true,minute_of_day=excluded.minute_of_day,
 time_zone=excluded.time_zone,word_threshold=excluded.word_threshold,updated_at=now() returning * into r;
 return to_jsonb(r);
end $$;
revoke all on function public.set_hwmt_schedule(boolean,integer,text,integer) from public,anon;
grant execute on function public.set_hwmt_schedule(boolean,integer,text,integer) to authenticated;
create function public.validate_hwmt_schedule() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from pg_timezone_names where name=new.time_zone) then raise exception 'Invalid time zone' using errcode='22023';end if;
 if current_user='authenticated' then
  if not new.managed then raise exception 'Backend handover cannot silently revert';end if;
  if tg_op='INSERT' then new.first_day:=(now() at time zone new.time_zone)::date;
  elsif new.first_day<>old.first_day then raise exception 'Activation day is immutable';end if;
 end if;
 return new;
end $$;
revoke all on function public.validate_hwmt_schedule() from public,anon,authenticated;
create trigger validate_hwmt_schedule before insert or update on public.hwmt_backend_settings for each row execute function public.validate_hwmt_schedule();
-- A managed day cannot be overwritten by an old phone's independent analyzer.
create function public.guard_backend_hwmt_writer() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if current_user in ('authenticated','anon') and exists(select 1 from public.hwmt_backend_settings where user_id=new.user_id and managed and new.day_key>=first_day)
 then raise exception 'HWMT is managed by backend; refresh findings' using errcode='40001';end if;
 return new;
end $$;
revoke all on function public.guard_backend_hwmt_writer() from public,anon,authenticated;
create trigger guard_backend_hwmt_writer before insert or update on public.daily_findings for each row execute function public.guard_backend_hwmt_writer();
-- Worker operations are invoker-only and unavailable to mobile/anonymous clients.
create function public.claim_hwmt_backend(p_now timestamptz default now()) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare cfg public.hwmt_backend_settings; d date; fingerprint text; j public.hwmt_backend_jobs; f public.daily_findings;
 rows jsonb; refs jsonb; due boolean; local_now timestamp;
begin
 for cfg in select * from public.hwmt_backend_settings where enabled order by updated_at for update skip locked loop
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
   insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision)
    values(cfg.user_id,d,fingerprint,'running',gen_random_uuid(),p_now+interval '3 minutes',coalesce(f.revision,0))
    on conflict(user_id,id) do update set state='running',lease=gen_random_uuid(),lease_until=p_now+interval '3 minutes',attempts=case when public.hwmt_backend_jobs.state='waiting' then 1 else public.hwmt_backend_jobs.attempts+1 end,finding_revision=coalesce(f.revision,0),error_code=null returning * into j;
   insert into public.hwmt_backend_sources select cfg.user_id,j.id,x->>'key',(x->>'revision')::bigint from jsonb_array_elements(refs) x on conflict do nothing;
   due:=d<local_now::date or extract(hour from local_now)*60+extract(minute from local_now)>=cfg.minute_of_day;
   return jsonb_build_object('job',to_jsonb(j),'settings',to_jsonb(cfg),'sessions',rows,'finding',f.payload,'due',due);
  end loop;
 end loop;
 return null;
end $$;
revoke all on function public.claim_hwmt_backend(timestamptz) from public,anon,authenticated;
grant execute on function public.claim_hwmt_backend(timestamptz) to service_role;
create function public.finish_hwmt_backend(p_owner uuid,p_id text,p_lease uuid,p_state text,p_payload jsonb default null,p_error text default null) returns boolean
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
 update public.hwmt_backend_jobs set state=p_state,error_code=p_error,lease_until=now()+interval '5 minutes',
  completed_at=case when p_state='complete' then now() else null end where user_id=p_owner and id=p_id;
 return true;
end $$;
revoke all on function public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text) from public,anon,authenticated;
grant execute on function public.finish_hwmt_backend(uuid,text,uuid,text,jsonb,text) to service_role;
