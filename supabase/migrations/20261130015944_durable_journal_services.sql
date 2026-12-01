begin;
create table journal_private.service_control(id boolean primary key default true check(id),allow_new boolean not null default false);
insert into journal_private.service_control default values;
alter table journal_private.service_control enable row level security;
revoke all on journal_private.service_control from public,anon,authenticated,service_role;
create table journal_private.service_instances (
 id uuid primary key, kind text not null check(kind in ('supervisor','watchdog')),
 host_group text not null check(length(host_group) between 1 and 128), heartbeat timestamptz not null default now()
);
create table journal_private.service_work (
 user_id uuid not null references auth.users(id) on delete cascade,
 id text not null check(id ~ '^[a-fA-F0-9-]{36}$' or id ~ '^[a-fA-F0-9]{64}$'),
 session_id uuid not null, consent_id uuid not null, operation text not null,
 source_key text, source_revision bigint,
 request_hash text not null check(request_hash ~ '^[a-f0-9]{64}$'), body jsonb not null, result jsonb,
 state text not null default 'queued' check(state in ('queued','leased','dispatching','complete','rejected','unknown','denied')),
 claim uuid, lease_until timestamptz, legacy_claim uuid, coordination_token uuid,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 primary key(user_id,id), foreign key(user_id,source_key) references public.session_conversations(user_id,record_key) on delete cascade,
 unique(user_id,request_hash), check(octet_length(body::text)<=2097152),check(result is null or octet_length(result::text)<=4194304)
);
create table journal_private.call_controls (
 user_id uuid not null references auth.users(id) on delete cascade, talk_id uuid not null,
 session_id uuid not null, consent_id uuid not null, request_hash text not null check(request_hash ~ '^[a-f0-9]{64}$'),
 controller uuid not null references journal_private.service_instances(id), claim uuid not null default gen_random_uuid(), setup_claim uuid not null default gen_random_uuid(),
 provider_id text check(length(provider_id) between 1 and 256 and provider_id ~ '^[A-Za-z0-9_-]+$'),
 state text not null default 'starting' check(state in ('starting','open','closing','closed','unknown','rejected')),
 client_lease boolean not null, client_until timestamptz not null default now()+interval '45 seconds',
 heartbeat timestamptz not null default now(), seconds numeric check(seconds>=0 and seconds<=1000000000000), final boolean not null default false,
 created_at timestamptz not null default now(), primary key(user_id,talk_id)
);
create unique index journal_call_provider_identity on journal_private.call_controls(provider_id) where provider_id is not null;
create unique index journal_call_one_active_owner on journal_private.call_controls(user_id) where state in ('starting','open','closing','unknown');
alter table journal_private.service_instances enable row level security;
alter table journal_private.service_work enable row level security;
alter table journal_private.call_controls enable row level security;
revoke all on journal_private.service_instances,journal_private.service_work,journal_private.call_controls from public,anon,authenticated,service_role;

create function journal_private.work_source_current(w journal_private.service_work) returns boolean
language sql stable security definer set search_path='' as $$
 select journal_internal.shared_text_authorized(w.user_id,w.session_id,w.consent_id)
  and (w.operation<>'talkOrganization' or exists(select 1 from public.session_conversations s
    where s.user_id=w.user_id and s.record_key=lower(w.body->>'sessionID') and s.revision=(w.body->>'revision')::bigint
     and s.payload->>'schemaVersion'='4' and s.payload->>'state' in ('ended','interrupted') and s.payload->>'endedAt' is not null
     and lower(s.payload->>'conversationID')=lower(w.body->>'sessionID') and s.payload->>'revision'=w.body->>'revision'
     and jsonb_typeof(s.payload->'transcript')='string' and length(btrim(s.payload->>'transcript'))>0 and octet_length(s.payload->>'transcript')<=2097152));
$$;
revoke all on function journal_private.work_source_current(journal_private.service_work) from public,anon,authenticated,service_role;

create function public.enqueue_journal_work(p_owner uuid,p_session uuid,p_consent uuid,p_id text,p_operation text,p_body jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w journal_private.service_work; h text;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 if not journal_internal.shared_text_authorized(p_owner,p_session,p_consent) then raise exception 'Permission changed' using errcode='42501';end if;
 if p_operation not in ('organization','reflection','dayMemoryEvidence','legacyOrganization','talkOrganization') or jsonb_typeof(p_body) is distinct from 'object' then raise exception 'Invalid work';end if;
 h:=encode(sha256(convert_to(p_operation||':'||p_body::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended('journal_work_input:'||p_owner::text||h,0));
 select * into w from journal_private.service_work where user_id=p_owner and (id=lower(p_id) or request_hash=h) order by (id=lower(p_id)) desc limit 1 for update;
 if not found then
  insert into journal_private.service_work(user_id,id,session_id,consent_id,operation,request_hash,body,source_key,source_revision)
  values(p_owner,lower(p_id),p_session,p_consent,p_operation,h,p_body,
   case when p_operation='talkOrganization' then lower(p_body->>'sessionID') else null end,
   case when p_operation='talkOrganization' then (p_body->>'revision')::bigint else null end) returning * into w;
 end if;
 if w.request_hash<>h then raise exception 'Retained work identity changed' using errcode='40001';end if;
 if w.session_id<>p_session or w.consent_id<>p_consent then
  if w.state in ('dispatching','unknown') then raise exception 'Earlier dispatch unresolved' using errcode='40001';end if;
  update journal_private.service_work set session_id=p_session,consent_id=p_consent,
   state=case when state in ('queued','leased','denied','rejected') then 'queued' else state end,
   body=case when state<>'complete' then p_body else body end,claim=case when state<>'complete' then null else claim end,
   updated_at=now() where user_id=w.user_id and id=w.id returning * into w;
 end if;
 if not journal_private.work_source_current(w) then raise exception 'Source changed' using errcode='40001';end if;
 -- A repeated explicit submit may retry only a known rejection, never an uncertain dispatch.
 if w.state='rejected' then update journal_private.service_work set state='queued',claim=null,legacy_claim=null,body=p_body,updated_at=now() where user_id=p_owner and id=w.id;end if;
 return jsonb_build_object('id',w.id,'state',case when w.state='rejected' then 'queued' else w.state end);
end $$;
create function public.read_journal_work(p_owner uuid,p_session uuid,p_consent uuid,p_id text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w journal_private.service_work;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into strict w from journal_private.service_work where user_id=p_owner and id=lower(p_id) for share;
 if w.session_id<>p_session or w.consent_id<>p_consent or not journal_private.work_source_current(w) then raise exception 'Permission or source changed' using errcode='42501';end if;
 return jsonb_build_object('id',w.id,'state',w.state,'result',case when w.state='complete' then w.result else null end);
end $$;
create function public.claim_journal_work() returns jsonb
language plpgsql security definer set search_path='' as $$
declare w journal_private.service_work;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 if not exists(select 1 from journal_private.service_control where allow_new) then return null;end if;
 -- No dispatched request is reclaimed for inference, even after a worker crash.
 update journal_private.service_work set state='unknown',updated_at=now() where state='dispatching' and lease_until<now();
 update journal_private.service_work set state='queued',claim=null where state='leased' and lease_until<now();
 select * into w from journal_private.service_work where state='queued' and not exists(select 1 from journal_private.service_work a where a.user_id=service_work.user_id and a.state in ('leased','dispatching')) order by created_at for update skip locked limit 1;
 if not found then return null;end if;
 if not pg_try_advisory_xact_lock(hashtextextended('journal_work_owner:'||w.user_id::text,0)) or exists(select 1 from journal_private.service_work a where a.user_id=w.user_id and a.state in ('leased','dispatching')) then return null;end if;
 if not journal_private.work_source_current(w) then
  update journal_private.service_work set state='denied',updated_at=now() where user_id=w.user_id and id=w.id;return null;
 end if;
 update journal_private.service_work set state='leased',claim=gen_random_uuid(),lease_until=now()+interval '60 seconds',updated_at=now() where user_id=w.user_id and id=w.id returning * into w;
 return to_jsonb(w);
end $$;
create function public.dispatch_journal_work(p_owner uuid,p_id text,p_claim uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w journal_private.service_work; reservation jsonb; source jsonb; coordination uuid;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into strict w from journal_private.service_work where user_id=p_owner and id=p_id for update;
 if not exists(select 1 from journal_private.service_control where allow_new) then return null;end if;
 if w.state<>'leased' or w.claim<>p_claim or w.lease_until<=now() or not journal_private.work_source_current(w) then return null;end if;
 coordination:=public.acquire_journal_ai_request(w.user_id,w.session_id,w.consent_id);
 if coordination is null then return null;end if;
 if w.operation='talkOrganization' then
  select payload into strict source from public.session_conversations where user_id=w.user_id and record_key=lower(w.body->>'sessionID') and revision=(w.body->>'revision')::bigint for share;
  reservation:=public.reserve_talk_organization(w.user_id,(w.body->>'sessionID')::uuid,(w.body->>'revision')::bigint);
  if reservation->>'status'='complete' then
   update journal_private.service_work set state='complete',result=reservation->'result',updated_at=now() where user_id=w.user_id and id=w.id;
   perform public.release_journal_ai_request(w.user_id,coordination);
   return jsonb_build_object('cached',true);
  end if;
  if reservation->>'status'<>'reserved' then
   update journal_private.service_work set state='unknown',updated_at=now() where user_id=w.user_id and id=w.id;perform public.release_journal_ai_request(w.user_id,coordination);return null;
  end if;
 end if;
 update journal_private.service_work set state='dispatching',body=case when operation='talkOrganization' then body else '{}'::jsonb end,coordination_token=coordination,legacy_claim=(reservation->>'claim')::uuid,lease_until=now()+interval '15 minutes',updated_at=now() where user_id=w.user_id and id=w.id;
 return jsonb_build_object('body',w.body,'operation',w.operation,'transcript',source->>'transcript');
end $$;
create function public.journal_work_current(p_owner uuid,p_id text,p_claim uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare w journal_private.service_work;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into w from journal_private.service_work where user_id=p_owner and id=p_id and claim=p_claim and state in ('dispatching','unknown') for update;
 if not found or not journal_private.work_source_current(w) or not public.journal_ai_request_current(w.user_id,w.session_id,w.consent_id,w.coordination_token) then return false;end if;
 update journal_internal.text_ai_leases set expires_at=now()+interval '360 seconds' where user_id=w.user_id and token=w.coordination_token;
 return true;
end $$;
create function public.finish_journal_work(p_owner uuid,p_id text,p_claim uuid,p_state text,p_result jsonb default null) returns boolean
language plpgsql security definer set search_path='' as $$
declare w journal_private.service_work;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into strict w from journal_private.service_work where user_id=p_owner and id=p_id for update;
 if w.claim=p_claim and w.state='complete' and p_state='complete' and w.result=p_result then return true;end if;
 if w.claim is distinct from p_claim or w.state not in ('leased','dispatching','unknown') or p_state not in ('complete','rejected','unknown') then return false;end if;
 if p_state='complete' then
  if w.state='leased' then return false;end if;
  if p_result is null or not journal_private.work_source_current(w) then return false;end if;
  if w.operation='talkOrganization' and not public.complete_talk_organization(w.user_id,(w.body->>'sessionID')::uuid,(w.body->>'revision')::bigint,w.legacy_claim,p_result) then return false;end if;
 elsif p_state='rejected' and w.operation='talkOrganization' and w.legacy_claim is not null then
  perform public.fail_talk_organization(w.user_id,(w.body->>'sessionID')::uuid,(w.body->>'revision')::bigint,w.legacy_claim);
 end if;
 perform public.release_journal_ai_request(w.user_id,w.coordination_token);
 update journal_private.service_work set state=p_state,result=case when p_state='complete' then p_result else null end,updated_at=now() where user_id=p_owner and id=p_id;
 return true;
end $$;

create function public.touch_journal_service(p_id uuid,p_kind text,p_host text) returns void
language plpgsql security definer set search_path='' as $$
begin
 insert into journal_private.service_instances(id,kind,host_group) values(p_id,p_kind,p_host)
 on conflict(id) do update set heartbeat=now() where service_instances.kind=excluded.kind and service_instances.host_group=excluded.host_group;
 if not found then raise exception 'Service identity changed';end if;
end $$;
create function public.begin_journal_call(p_owner uuid,p_talk uuid,p_session uuid,p_consent uuid,p_controller uuid,p_hash text,p_client_lease boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls; host text;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 if not journal_internal.shared_text_authorized(p_owner,p_session,p_consent) then raise exception 'Permission changed' using errcode='42501';end if;
 if not exists(select 1 from journal_private.service_control where allow_new) then raise exception 'New service admission paused';end if;
 select host_group into strict host from journal_private.service_instances where id=p_controller and kind='supervisor' and heartbeat>now()-interval '30 seconds';
 if not exists(select 1 from journal_private.service_instances where kind='watchdog' and host_group<>host and heartbeat>now()-interval '30 seconds') then raise exception 'Independent watchdog unavailable';end if;
 insert into journal_private.call_controls(user_id,talk_id,session_id,consent_id,request_hash,controller,client_lease)
 values(p_owner,p_talk,p_session,p_consent,p_hash,p_controller,p_client_lease) on conflict do nothing returning * into c;
 if not found then return null;end if; -- Never recreate a paid call on replay.
 return to_jsonb(c);
end $$;
create function public.update_journal_call(p_owner uuid,p_talk uuid,p_claim uuid,p_action text,p_provider text default null,p_seconds numeric default null) returns boolean
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into strict c from journal_private.call_controls where user_id=p_owner and talk_id=p_talk for update;
 if c.claim<>p_claim or c.state in ('closed','rejected') then return false;end if;
 if p_action='touch' then
  if c.heartbeat<=now()-interval '45 seconds' or not journal_internal.shared_text_authorized(c.user_id,c.session_id,c.consent_id) or (c.client_lease and c.client_until<=now()) then return false;end if;
 elsif p_action='provider' then
  if c.state<>'starting' or c.provider_id is not null or p_provider is null then return false;end if;
 elsif p_action='open' then
  if c.state<>'starting' or c.provider_id is null or not journal_internal.shared_text_authorized(c.user_id,c.session_id,c.consent_id) then return false;end if;
 elsif p_action='closed' then
  if c.provider_id is null then return false;end if;
 elsif p_action='rejected' then
  if c.state<>'starting' or c.provider_id is not null then return false;end if;
 elsif p_action not in ('closing','closed','unknown','usage') then return false;
 end if;
 if p_action='usage' and (p_seconds is null or p_seconds<coalesce(c.seconds,0)) then return false;end if;
 update journal_private.call_controls set heartbeat=now(),provider_id=case when p_action='provider' then p_provider else provider_id end,
  state=case when p_action in ('open','closing','closed','unknown','rejected') then p_action else state end,
  seconds=case when p_seconds is not null and p_seconds>=coalesce(seconds,0) then p_seconds else seconds end,
  final=(p_action='closed' and p_seconds is not null) where user_id=p_owner and talk_id=p_talk;
 return true;
end $$;
create function public.pulse_journal_call(p_owner uuid,p_talk uuid,p_session uuid,p_consent uuid,p_close boolean default false) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into strict c from journal_private.call_controls where user_id=p_owner and talk_id=p_talk for update;
 if c.session_id<>p_session or c.consent_id<>p_consent or not journal_internal.shared_text_authorized(p_owner,p_session,p_consent) then raise exception 'Permission changed' using errcode='42501';end if;
 update journal_private.call_controls set client_until=now()+interval '45 seconds',state=case when p_close and state in ('starting','open') then 'closing' else state end where user_id=p_owner and talk_id=p_talk returning * into c;
 return jsonb_build_object('state',c.state,'seconds',c.seconds,'final',c.final);
end $$;
create function public.claim_orphan_journal_call(p_controller uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 if not exists(select 1 from journal_private.service_instances where id=p_controller and kind='watchdog' and heartbeat>now()-interval '30 seconds') then return null;end if;
 select * into c from journal_private.call_controls where state not in ('closed','rejected') and heartbeat<now()-interval '45 seconds'
 and (controller=p_controller or (select host_group from journal_private.service_instances where id=controller)<>(select host_group from journal_private.service_instances where id=p_controller)) order by heartbeat for update skip locked limit 1;
 if not found then return null;end if;
 update journal_private.call_controls set controller=p_controller,claim=gen_random_uuid(),heartbeat=now(),state=case when provider_id is null then 'unknown' else 'closing' end where user_id=c.user_id and talk_id=c.talk_id returning * into c;
 return to_jsonb(c);
end $$;
create function public.journal_call_state(p_owner uuid,p_talk uuid,p_claim uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('state',state,'valid',journal_internal.shared_text_authorized(user_id,session_id,consent_id) and (not client_lease or client_until>now()) and exists(select 1 from journal_private.service_instances watchdog join journal_private.service_instances primary_host on primary_host.id=controller where watchdog.kind='watchdog' and watchdog.host_group<>primary_host.host_group and watchdog.heartbeat>now()-interval '30 seconds')) from journal_private.call_controls where user_id=p_owner and talk_id=p_talk and claim=p_claim;
$$;
create function public.journal_service_readiness() returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('durableWork',1,'supervisedCalls',1,'allowNew',
  exists(select 1 from journal_private.service_control where allow_new) and
  exists(select 1 from journal_private.service_instances primary_host join journal_private.service_instances watchdog on watchdog.host_group<>primary_host.host_group
   where primary_host.kind='supervisor' and watchdog.kind='watchdog' and primary_host.heartbeat>now()-interval '30 seconds' and watchdog.heartbeat>now()-interval '30 seconds'));
$$;
-- Terminal provider facts are keyed by immutable provider identity, independent of controller takeover.
create function public.record_journal_call_terminal(p_owner uuid,p_talk uuid,p_provider text,p_seconds numeric default null,p_setup uuid default null) returns boolean
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 select * into c from journal_private.call_controls where user_id=p_owner and talk_id=p_talk for update;
 if not found then return false;end if;
 if c.provider_id is null and p_setup is not null and c.setup_claim=p_setup and c.state<>'rejected' then
  update journal_private.call_controls set provider_id=p_provider where user_id=p_owner and talk_id=p_talk;
  c.provider_id:=p_provider;
 end if;
 if c.provider_id is distinct from p_provider or p_provider is null or (p_seconds is not null and (p_seconds<coalesce(c.seconds,0) or p_seconds>1000000000000)) then return false;end if;
 update journal_private.call_controls set state='closed',heartbeat=now(),seconds=coalesce(p_seconds,seconds),final=(final or p_seconds is not null) where user_id=p_owner and talk_id=p_talk;
 return true;
end $$;
-- Integrate new content with existing erasure inventory, never with ordinary consent withdrawal.
create function journal_private.guard_service_day_erasure() returns trigger
language plpgsql security definer set search_path='' as $$
declare owner_id uuid; deleting boolean;
begin
 owner_id:=case when tg_op='DELETE' then old.user_id else new.user_id end;
 deleting:=tg_op='DELETE' or coalesce((to_jsonb(new)->>'deleted')::boolean,false);
 if deleting and not exists(select 1 from journal_internal.account_deletions where user_id=owner_id)
  and exists(select 1 from journal_private.service_work where user_id=owner_id and operation<>'talkOrganization' and (body<>'{}'::jsonb or result is not null)) then
  raise exception 'Exact source inventory needed before day erasure; retained work kept';
 end if;
 if tg_op='DELETE' then return old;end if;
 return new;
end $$;
revoke all on function journal_private.guard_service_day_erasure() from public,anon,authenticated,service_role;
create trigger guard_service_day_inventory before insert or update on journal_internal.day_deletions for each row execute function journal_private.guard_service_day_erasure();
create trigger guard_service_journal_erasure before delete on public.journal_entries for each row execute function journal_private.guard_service_day_erasure();
create trigger guard_service_session_erasure before delete on public.session_conversations for each row execute function journal_private.guard_service_day_erasure();
create function journal_private.redact_service_content() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='account_deletions' then
  update journal_private.service_work set body='{}',result=null,state='denied',updated_at=now() where user_id=new.user_id;
  update journal_private.call_controls set state='closing' where user_id=new.user_id and state not in ('closed','rejected');
 elsif coalesce((to_jsonb(new)->>'deleted')::boolean,false) then
  update journal_private.service_work w set body='{}',result=null,state='denied',updated_at=now()
   where w.user_id=new.user_id and w.operation='talkOrganization' and exists(select 1 from public.session_conversations s where s.user_id=w.user_id and s.record_key=w.source_key and s.day_key=new.day_key);
 end if;
 return new;
end $$;
revoke all on function journal_private.redact_service_content() from public,anon,authenticated,service_role;
create trigger redact_journal_work_account after insert or update on journal_internal.account_deletions for each row execute function journal_private.redact_service_content();
create trigger redact_journal_work_day after insert or update on journal_internal.day_deletions for each row execute function journal_private.redact_service_content();
create function journal_private.guard_call_owner_erasure() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from journal_private.call_controls where user_id=old.id and state not in ('closed','rejected')) then raise exception 'Remote call closure unresolved';end if;
 return old;
end $$;
revoke all on function journal_private.guard_call_owner_erasure() from public,anon,authenticated,service_role;
create trigger retain_unresolved_call_control before delete on auth.users for each row execute function journal_private.guard_call_owner_erasure();
-- Every mutation above is private service authority, never a client-selected owner API.
do $$declare f record;begin
 for f in select p.oid::regprocedure as signature from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname in ('enqueue_journal_work','read_journal_work','claim_journal_work','dispatch_journal_work','journal_work_current','finish_journal_work','touch_journal_service','begin_journal_call','update_journal_call','pulse_journal_call','claim_orphan_journal_call','journal_call_state','journal_service_readiness','record_journal_call_terminal') loop
  execute format('revoke all on function %s from public,anon,authenticated',f.signature);
  execute format('grant execute on function %s to service_role',f.signature);
 end loop;
end $$;
commit;
