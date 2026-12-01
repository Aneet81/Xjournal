-- Narrow request coordination only; no journal/content copy, signup or consent changes.
set local lock_timeout='10s';
create table journal_internal.text_ai_leases (
 user_id uuid primary key references auth.users(id) on delete cascade,
 token uuid not null, session_id uuid not null, expires_at timestamptz not null
);
alter table journal_internal.text_ai_leases enable row level security;
revoke all on journal_internal.text_ai_leases from public,anon,authenticated,service_role;
create function public.text_ai_lease_current(p_owner uuid,p_session uuid,p_token uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 return exists(select 1 from journal_internal.text_ai_leases l
  join auth.sessions s on s.id=l.session_id and s.user_id=l.user_id
  join auth.users u on u.id=l.user_id
  where l.user_id=p_owner and l.session_id=p_session and l.token=p_token and l.expires_at>now()
   and (s.not_after is null or s.not_after>now()) and u.deleted_at is null and u.email_confirmed_at is not null
   and (u.banned_until is null or u.banned_until<=now())
   and exists(select 1 from journal_private.owner_emails o where o.email=lower(u.email))
   and not exists(select 1 from journal_internal.account_deletions a where a.user_id=p_owner)
   and not exists(select 1 from journal_internal.day_deletions d where d.user_id=p_owner));
end $$;
create function public.acquire_text_ai_lease(p_owner uuid,p_session uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare chosen uuid:=gen_random_uuid(); acquired uuid;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 -- Insert is conditional, so blocked/invalid callers leave no new metadata.
 if not exists(select 1 from auth.sessions s join auth.users u on u.id=s.user_id
   join journal_private.owner_emails o on o.email=lower(u.email)
   where s.id=p_session and s.user_id=p_owner and (s.not_after is null or s.not_after>now())
   and u.deleted_at is null and u.email_confirmed_at is not null and (u.banned_until is null or u.banned_until<=now()))
 or exists(select 1 from journal_internal.account_deletions a where a.user_id=p_owner)
 or exists(select 1 from journal_internal.day_deletions d where d.user_id=p_owner) then return null;end if;
 insert into journal_internal.text_ai_leases(user_id,token,session_id,expires_at)
 values(p_owner,chosen,p_session,now()+interval '180 seconds')
 on conflict(user_id) do update set token=excluded.token,session_id=excluded.session_id,expires_at=excluded.expires_at
 where journal_internal.text_ai_leases.expires_at<=now() returning token into acquired;
 return acquired;
end $$;
create function public.release_text_ai_lease(p_owner uuid,p_token uuid) returns void
language sql security definer set search_path='' as $$
 delete from journal_internal.text_ai_leases where user_id=p_owner and token=p_token;
$$;
revoke all on function public.text_ai_lease_current(uuid,uuid,uuid),public.acquire_text_ai_lease(uuid,uuid),public.release_text_ai_lease(uuid,uuid) from public,anon,authenticated;
grant execute on function public.text_ai_lease_current(uuid,uuid,uuid),public.acquire_text_ai_lease(uuid,uuid),public.release_text_ai_lease(uuid,uuid) to service_role;
