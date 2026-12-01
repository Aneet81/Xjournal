begin;
-- Reconcile the deployed private lease store without discarding active request metadata.
create table if not exists journal_internal.text_ai_leases (
 user_id uuid primary key references auth.users(id) on delete cascade,
 token uuid not null, session_id uuid not null, expires_at timestamptz not null
);
alter table journal_internal.text_ai_leases add column if not exists consent_id uuid;
alter table journal_internal.text_ai_leases enable row level security;
revoke all on journal_internal.text_ai_leases from public,anon,authenticated,service_role;

create function journal_internal.shared_text_authorized(p_owner uuid,p_session uuid,p_consent uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select p_consent is not null and exists(
  select 1 from auth.sessions s join auth.users u on u.id=s.user_id
  join public.hwmt_backend_settings c on c.user_id=u.id
  where s.id=p_session and s.user_id=p_owner
   and (s.not_after is null or s.not_after>now())
   and nullif(btrim(u.email),'') is not null and u.email_confirmed_at is not null
   and to_jsonb(u)->>'deleted_at' is null
   and coalesce(nullif(to_jsonb(u)->>'banned_until','')::timestamptz,'-infinity')<=now()
   and coalesce((to_jsonb(u)->>'is_anonymous')::boolean,false)=false
   and c.ai_consent_version=1 and c.ai_consent_at<=now() and c.ai_consent_id=p_consent
   and not exists(select 1 from journal_internal.account_deletions a where a.user_id=p_owner)
   and not exists(select 1 from journal_internal.day_deletions d where d.user_id=p_owner)
 );
$$;
revoke all on function journal_internal.shared_text_authorized(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function public.acquire_journal_ai_request(p_owner uuid,p_session uuid,p_consent uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare chosen uuid:=gen_random_uuid(); acquired uuid;
begin
 perform pg_catalog.pg_advisory_xact_lock_shared(pg_catalog.hashtextextended('xjournal_privacy_writes',0));
 if not journal_internal.shared_text_authorized(p_owner,p_session,p_consent) then return null;end if;
 insert into journal_internal.text_ai_leases(user_id,token,session_id,expires_at,consent_id)
 values(p_owner,chosen,p_session,now()+interval '360 seconds',p_consent)
 on conflict(user_id) do update set token=excluded.token,session_id=excluded.session_id,expires_at=excluded.expires_at,consent_id=excluded.consent_id
 where journal_internal.text_ai_leases.expires_at<=now() returning token into acquired;
 return acquired;
end $$;
create function public.journal_ai_request_current(p_owner uuid,p_session uuid,p_consent uuid,p_token uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
 perform pg_catalog.pg_advisory_xact_lock_shared(pg_catalog.hashtextextended('xjournal_privacy_writes',0));
 return journal_internal.shared_text_authorized(p_owner,p_session,p_consent) and exists(
  select 1 from journal_internal.text_ai_leases where user_id=p_owner and token=p_token and session_id=p_session and consent_id=p_consent and expires_at>now());
end $$;
create function public.release_journal_ai_request(p_owner uuid,p_token uuid) returns void
language sql security definer set search_path='' as $$
 delete from journal_internal.text_ai_leases where user_id=p_owner and token=p_token;
$$;
revoke all on function public.acquire_journal_ai_request(uuid,uuid,uuid),public.journal_ai_request_current(uuid,uuid,uuid,uuid),public.release_journal_ai_request(uuid,uuid) from public,anon,authenticated;
grant execute on function public.acquire_journal_ai_request(uuid,uuid,uuid),public.journal_ai_request_current(uuid,uuid,uuid,uuid),public.release_journal_ai_request(uuid,uuid) to service_role;
commit;
