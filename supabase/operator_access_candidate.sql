-- Local candidate only. No operator identities or member data are provisioned here.
-- Deploy separately after schema/session compatibility, backup and rollback review.
create table journal_private.app_operators (
 user_id uuid primary key references auth.users(id) on delete cascade,
 created_at timestamptz not null default now()
);
alter table journal_private.app_operators enable row level security;
revoke all on journal_private.app_operators from public, anon, authenticated;

create function journal_private.require_app_operator() returns void
language plpgsql security definer set search_path='' as $$
begin
 if not exists (
  select 1 from journal_private.app_operators o
  join auth.users u on u.id=o.user_id
  join auth.sessions s on s.user_id=u.id
  where o.user_id=auth.uid() and u.email_confirmed_at is not null
   and u.deleted_at is null and (u.banned_until is null or u.banned_until<=now())
   and s.id::text=auth.jwt()->>'session_id'
   and (s.not_after is null or s.not_after>now())
 ) then raise exception 'Operator access required' using errcode='42501'; end if;
end $$;
revoke all on function journal_private.require_app_operator() from public, anon, authenticated;

create function journal_private.app_operator_overview() returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 perform journal_private.require_app_operator();
 return jsonb_build_object(
  'checked_at',now(),
  'accounts',(select count(*) from auth.users where deleted_at is null),
  'approved_accounts',(select count(*) from auth.users u join journal_private.owner_emails e on lower(u.email)=e.email where u.deleted_at is null and u.email_confirmed_at is not null),
  'journal_days',(select count(*) from public.journal_entries),
  'saved_talks',(select count(*) from public.session_conversations),
  'jobs_needing_attention',(select count(*) from public.hwmt_backend_jobs where state in ('failed','held')),
  'latest_save_at',(select max(updated_at) from public.session_conversations),
  'billing',null,'live_devices',null
 );
end $$;

create function journal_private.app_operator_accounts(p_after uuid default null,p_limit integer default 50) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform journal_private.require_app_operator();
 if p_limit not between 1 and 100 or p_limit is null then raise exception 'Invalid page size' using errcode='22023'; end if;
 select coalesce(jsonb_agg(to_jsonb(a) order by a.id),'[]'::jsonb) into result from (
  select u.id,u.email,u.created_at,(u.email_confirmed_at is not null) as confirmed,
   exists(select 1 from journal_private.owner_emails e where e.email=lower(u.email)) as allowed
  from auth.users u where u.deleted_at is null and (p_after is null or u.id>p_after)
  order by u.id limit p_limit
 ) a;
 return result;
end $$;

create function journal_private.app_operator_set_access(p_user_id uuid,p_allowed boolean,p_expected boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare address text; confirmed boolean; current_allowed boolean;
begin
 perform journal_private.require_app_operator();
 if p_user_id is null or p_allowed is null or p_expected is null then raise exception 'Invalid access request' using errcode='22023'; end if;
 select lower(email),email_confirmed_at is not null into address,confirmed from auth.users where id=p_user_id and deleted_at is null for share;
 if address is null or not confirmed then raise exception 'Confirmed account required' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(address,17));
 select exists(select 1 from journal_private.owner_emails where email=address) into current_allowed;
 if not p_allowed then update public.hwmt_backend_settings set enabled=false,updated_at=now() where user_id=p_user_id; end if;
 if current_allowed=p_allowed then return jsonb_build_object('id',p_user_id,'allowed',current_allowed); end if;
 if current_allowed<>p_expected then raise exception 'Access changed; refresh and retry' using errcode='40001'; end if;
 if p_allowed then insert into journal_private.owner_emails(email) values(address) on conflict do nothing;
 else delete from journal_private.owner_emails where email=address; end if;
 return jsonb_build_object('id',p_user_id,'allowed',p_allowed);
end $$;

create function public.app_operator_overview() returns jsonb
language sql security invoker set search_path='' as $$ select journal_private.app_operator_overview() $$;
create function public.app_operator_accounts(p_after uuid default null,p_limit integer default 50) returns jsonb
language sql security invoker set search_path='' as $$ select journal_private.app_operator_accounts(p_after,p_limit) $$;
create function public.app_operator_set_access(p_user_id uuid,p_allowed boolean,p_expected boolean) returns jsonb
language sql security invoker set search_path='' as $$ select journal_private.app_operator_set_access(p_user_id,p_allowed,p_expected) $$;

revoke all on function journal_private.app_operator_overview(),journal_private.app_operator_accounts(uuid,integer),journal_private.app_operator_set_access(uuid,boolean,boolean) from public,anon;
revoke all on function public.app_operator_overview(),public.app_operator_accounts(uuid,integer),public.app_operator_set_access(uuid,boolean,boolean) from public,anon;
grant usage on schema journal_private to authenticated;
grant execute on function journal_private.app_operator_overview(),journal_private.app_operator_accounts(uuid,integer),journal_private.app_operator_set_access(uuid,boolean,boolean) to authenticated;
grant execute on function public.app_operator_overview(),public.app_operator_accounts(uuid,integer),public.app_operator_set_access(uuid,boolean,boolean) to authenticated;

-- Requires the existing consent-aware HWMT schema/worker. Permission and membership both apply.
create function journal_private.hwmt_member_allowed(p_owner uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from auth.users u join journal_private.owner_emails e on e.email=lower(u.email)
 where u.id=p_owner and u.email_confirmed_at is not null and u.deleted_at is null
 and (u.banned_until is null or u.banned_until<=now()))
$$;
revoke all on function journal_private.hwmt_member_allowed(uuid) from public,anon,authenticated;
grant usage on schema journal_private to service_role;
grant execute on function journal_private.hwmt_member_allowed(uuid) to service_role;
create or replace function public.hwmt_ai_sharing_allowed(p_owner uuid,p_consent_id uuid) returns boolean
language sql stable security invoker set search_path='' as $$
 select journal_private.hwmt_member_allowed(p_owner) and exists(
 select 1 from public.hwmt_backend_settings where user_id=p_owner and enabled
 and ai_consent_version=1 and ai_consent_at<=now() and ai_consent_id=p_consent_id)
$$;
revoke all on function public.hwmt_ai_sharing_allowed(uuid,uuid) from public,anon,authenticated;
grant execute on function public.hwmt_ai_sharing_allowed(uuid,uuid) to service_role;
