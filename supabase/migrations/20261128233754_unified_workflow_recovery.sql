begin;

-- Retained phone work must finish before the common server writer takes ownership.
alter table public.hwmt_backend_settings add column local_recovery_pending boolean not null default false;
create or replace function public.validate_hwmt_schedule() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from pg_catalog.pg_timezone_names where name=new.time_zone) then raise exception 'Invalid time zone' using errcode='22023';end if;
 if current_user='authenticated' then
  if not new.managed then
   if tg_op<>'UPDATE' or old.managed or new.enabled or new.ai_consent_version is not null or new.ai_consent_id is not null then
    raise exception 'Backend handover cannot silently revert';
   end if;
  end if;
  if tg_op='UPDATE' and old.local_recovery_pending and new.managed and new.ai_consent_version is not null then
   raise exception 'Retained analysis must finish before handover';
  end if;
  if new.ai_consent_version is null then new.local_recovery_pending:=false;
  elsif new.local_recovery_pending and (tg_op='INSERT' or not old.local_recovery_pending) then
   raise exception 'Use recovery preparation';
  end if;
  if tg_op='INSERT' then new.first_day:=(now() at time zone new.time_zone)::date;
  elsif new.first_day<>old.first_day then raise exception 'Activation day is immutable';end if;
 end if;
 return new;
end $$;

-- A migration of an already accepted combined choice, not an operator/account role.
create function public.prepare_journal_recovery(p_minute integer,p_zone text,p_threshold integer,p_consent_version integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare owner_id uuid:=auth.uid(); r public.hwmt_backend_settings;
begin
 perform pg_catalog.pg_advisory_xact_lock_shared(pg_catalog.hashtextextended('xjournal_privacy_writes',0));
 if exists(select 1 from journal_internal.account_deletions where user_id=owner_id) then raise exception 'Account deletion pending';end if;
 if owner_id is null or not journal_private.is_journal_owner() or p_consent_version is distinct from 1 then raise exception 'Journal permission required' using errcode='42501';end if;
 if p_minute not between 0 and 1439 or p_threshold not between 1200 and 20000 or not exists(select 1 from pg_catalog.pg_timezone_names where name=p_zone) then raise exception 'Invalid schedule' using errcode='22023';end if;
 insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day)
 values(owner_id,false,false,p_minute,p_zone,p_threshold,(now() at time zone p_zone)::date) on conflict(user_id) do nothing;
 select * into strict r from public.hwmt_backend_settings where user_id=owner_id for update;
 if r.managed then raise exception 'Server already owns analysis';end if;
 update public.hwmt_backend_settings set enabled=false,managed=false,local_recovery_pending=true,
  minute_of_day=p_minute,time_zone=p_zone,word_threshold=p_threshold,
  ai_consent_version=1,ai_consent_at=coalesce(ai_consent_at,now()),ai_consent_id=coalesce(ai_consent_id,gen_random_uuid()),updated_at=now()
 where user_id=owner_id returning * into r;
 return to_jsonb(r);
end $$;
revoke all on function public.prepare_journal_recovery(integer,text,integer,integer) from public,anon;
grant execute on function public.prepare_journal_recovery(integer,text,integer,integer) to authenticated;

create function journal_private.local_analysis_source_ids(p_payload jsonb) returns setof text
language sql immutable set search_path='' as $$
 select lower(value) from jsonb_array_elements_text(coalesce(p_payload#>'{hwmt,enrolledSessions}','[]'))
 union
 select lower(r.value->>'sessionID') from jsonb_array_elements(coalesce(p_payload#>'{hwmt,batches}','[]')) b(value)
 cross join lateral jsonb_array_elements(coalesce(b.value->'sourceRanges','[]')) r(value)
$$;
revoke all on function journal_private.local_analysis_source_ids(jsonb) from public,anon,authenticated;

create function public.complete_journal_recovery(p_consent_id uuid,p_sources jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare owner_id uuid:=auth.uid(); r public.hwmt_backend_settings; f public.daily_findings; item jsonb;
 source public.session_conversations; job_id text; expected text[]; supplied text[];
begin
 perform pg_catalog.pg_advisory_xact_lock_shared(pg_catalog.hashtextextended('xjournal_privacy_writes',0));
 if owner_id is null or not journal_private.is_journal_owner() then raise exception 'Journal permission required' using errcode='42501';end if;
 select * into strict r from public.hwmt_backend_settings where user_id=owner_id for update;
 if r.ai_consent_version is distinct from 1 or r.ai_consent_id is distinct from p_consent_id or p_consent_id is null then raise exception 'Journal permission changed' using errcode='42501';end if;
 if r.managed and not r.local_recovery_pending then return to_jsonb(r);end if;
 if not r.local_recovery_pending or r.managed then raise exception 'Recovery handover unavailable';end if;
 if jsonb_typeof(p_sources) is distinct from 'array' or jsonb_array_length(p_sources)>10000 then raise exception 'Invalid recovery manifest';end if;
 if exists(select 1 from journal_internal.account_deletions where user_id=owner_id) then raise exception 'Account deletion pending';end if;
 select coalesce(array_agg(distinct lower(e.value) order by lower(e.value)),array[]::text[]) into expected
 from public.daily_findings d cross join lateral journal_private.local_analysis_source_ids(d.payload) e(value)
 where d.user_id=owner_id and jsonb_array_length(coalesce(d.payload#>'{hwmt,batches}','[]'))>0;
 select coalesce(array_agg(lower(x->>'session_id') order by lower(x->>'session_id')),array[]::text[]) into supplied from jsonb_array_elements(p_sources) x;
 if supplied<>expected then raise exception 'Recovery source coverage changed';end if;
 for item in select value from jsonb_array_elements(p_sources) loop
  if jsonb_typeof(item) is distinct from 'object' or not (item ?& array['session_id','source_revision','day_key']) or jsonb_typeof(item->'session_id') is distinct from 'string' or jsonb_typeof(item->'day_key') is distinct from 'string' or jsonb_typeof(item->'source_revision') is distinct from 'number' or item-array['session_id','source_revision','day_key']<>'{}'::jsonb then raise exception 'Invalid recovery source';end if;
  select * into strict source from public.session_conversations where user_id=owner_id and record_key=lower(item->>'session_id') and day_key=(item->>'day_key')::date for share;
  if source.revision is distinct from (item->>'source_revision')::bigint or source.payload->>'schemaVersion'<>'4' or source.payload->>'state' not in ('ended','interrupted') then raise exception 'Recovery source revision changed';end if;
  if not exists(select 1 from public.daily_findings d cross join lateral journal_private.local_analysis_source_ids(d.payload) e(value) where d.user_id=owner_id and d.day_key=source.day_key and lower(e.value)=source.record_key and jsonb_array_length(coalesce(d.payload#>'{hwmt,batches}','[]'))>0) then raise exception 'Recovery source day changed';end if;
 end loop;
 for f in select * from public.daily_findings where user_id=owner_id and jsonb_array_length(coalesce(payload#>'{hwmt,batches}','[]'))>0 order by day_key for update loop
  select coalesce(array_agg(distinct lower(value) order by lower(value)),array[]::text[]) into expected from journal_private.local_analysis_source_ids(f.payload) e(value);
  select coalesce(array_agg(lower(value->>'session_id') order by lower(value->>'session_id')),array[]::text[]) into supplied from jsonb_array_elements(p_sources) where value->>'day_key'=f.day_key::text;
  if expected<>supplied then raise exception 'Recovery day coverage changed';end if;
  if lower(f.payload#>>'{hwmt,owner}') is distinct from 'account:'||owner_id::text then raise exception 'Recovery finding owner changed';end if;
  if coalesce(f.payload#>'{hwmt,continuationTarget}','null')<>'null'::jsonb or coalesce(f.payload#>'{hwmt,replacementTarget}','null')<>'null'::jsonb or jsonb_typeof(f.payload#>'{hwmt,epoch}') is distinct from 'number' or f.payload#>'{hwmt,epoch}' is distinct from f.payload#>'{hwmt,displayEpoch}' then raise exception 'Local recovery is unfinished';end if;
  if coalesce((f.payload#>>'{hwmt,reviewRequired}')::boolean,false) or coalesce(f.payload#>'{hwmt,pending}','null')<>'null'::jsonb or exists(select 1 from jsonb_array_elements(coalesce(f.payload#>'{hwmt,heldJobs}','[]')) h(value) where coalesce((h.value->>'epoch')::integer,0)>=coalesce((f.payload#>>'{hwmt,displayEpoch}')::integer,0)) then raise exception 'Local recovery is unfinished';end if;
  if exists(select 1 from journal_internal.day_deletions where user_id=owner_id and day_key=f.day_key and (deleted or generation<>0)) then raise exception 'Day deletion pending';end if;
  job_id:=md5('local-handover:'||owner_id::text||f.day_key::text||p_sources::text)||md5('local-handover-source:'||owner_id::text||f.day_key::text||p_sources::text);
  insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision,completed_at,ai_consent_id)
  values(owner_id,f.day_key,job_id,'complete',gen_random_uuid(),now(),f.revision,now(),r.ai_consent_id) on conflict(user_id,id) do nothing;
  for item in select value from jsonb_array_elements(p_sources) where value->>'day_key'=f.day_key::text order by value->>'session_id' loop
   select * into strict source from public.session_conversations where user_id=owner_id and record_key=lower(item->>'session_id') and day_key=f.day_key for share;
   if source.revision is distinct from (item->>'source_revision')::bigint or source.payload->>'state' not in ('ended','interrupted') then raise exception 'Recovery source revision changed';end if;
   insert into public.hwmt_backend_sources(user_id,job_id,session_key,source_revision) values(owner_id,job_id,source.record_key,source.revision) on conflict do nothing;
  end loop;
 end loop;
 update public.hwmt_backend_settings set managed=true,enabled=true,local_recovery_pending=false,updated_at=now()
 where user_id=owner_id returning * into r;
 return to_jsonb(r);
end $$;
revoke all on function public.complete_journal_recovery(uuid,jsonb) from public,anon;
grant execute on function public.complete_journal_recovery(uuid,jsonb) to authenticated;

-- Definite provider rejection is retryable; completed and unknown outcomes stay protected.
alter table journal_private.talk_organization_attempts add column retryable boolean not null default false;
create function public.fail_talk_organization(p_owner uuid,p_conversation uuid,p_revision bigint,p_claim uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
 update journal_private.talk_organization_attempts set retryable=true
 where owner_id=p_owner and conversation_key=p_conversation::text and revision=p_revision and claim=p_claim and result is null;
 return found;
end $$;
revoke all on function public.fail_talk_organization(uuid,uuid,bigint,uuid) from public,anon,authenticated;
grant execute on function public.fail_talk_organization(uuid,uuid,bigint,uuid) to service_role;

create or replace function public.reserve_talk_organization(p_owner uuid,p_conversation uuid,p_revision bigint) returns jsonb
language plpgsql security definer set search_path='' as $$
declare attempt journal_private.talk_organization_attempts%rowtype;
begin
 perform 1 from public.session_conversations where user_id=p_owner and record_key=p_conversation::text and revision=p_revision for share;
 if not found then return jsonb_build_object('status','stale');end if;
 insert into journal_private.talk_organization_attempts(owner_id,conversation_key,revision)
 values(p_owner,p_conversation::text,p_revision) on conflict do nothing returning * into attempt;
 if found then return jsonb_build_object('status','reserved','claim',attempt.claim);end if;
 select * into strict attempt from journal_private.talk_organization_attempts where owner_id=p_owner and conversation_key=p_conversation::text and revision=p_revision for update;
 if attempt.result is not null then return jsonb_build_object('status','complete','result',attempt.result);end if;
 if attempt.retryable then
  update journal_private.talk_organization_attempts set claim=gen_random_uuid(),retryable=false
  where owner_id=p_owner and conversation_key=p_conversation::text and revision=p_revision returning * into attempt;
  return jsonb_build_object('status','reserved','claim',attempt.claim);
 end if;
 return jsonb_build_object('status','pending');
end $$;
commit;
