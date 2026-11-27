-- Customer admission is verified Auth email, not a product-owner-maintained list.
-- Existing per-user RLS predicates, data, consent and owner_emails are untouched.
create or replace function journal_private.is_journal_owner() returns boolean
language sql stable security definer set search_path = '' as $$
 select exists (
  select 1 from auth.users u where u.id=(select auth.uid())
   and nullif(btrim(u.email),'') is not null and u.email_confirmed_at is not null
   and to_jsonb(u)->>'deleted_at' is null
   and coalesce(nullif(to_jsonb(u)->>'banned_until','')::timestamptz,'-infinity') <= now()
   and coalesce((to_jsonb(u)->>'is_anonymous')::boolean,false)=false
 )
$$;
revoke all on function journal_private.is_journal_owner() from public,anon;
grant execute on function journal_private.is_journal_owner() to authenticated;

-- Retain the old dashboard's restricted audience; this is not an app-admin grant.
create function journal_private.is_legacy_dashboard_user() returns boolean
language sql stable security definer set search_path = '' as $$
 select journal_private.is_journal_owner() and exists (
  select 1 from auth.users u join journal_private.owner_emails o on lower(u.email)=o.email
  where u.id=(select auth.uid())
 )
$$;
revoke all on function journal_private.is_legacy_dashboard_user() from public,anon;
grant execute on function journal_private.is_legacy_dashboard_user() to authenticated;
create function public.is_legacy_dashboard_user() returns boolean
language sql stable security invoker set search_path = '' as $$
 select journal_private.is_legacy_dashboard_user()
$$;
revoke all on function public.is_legacy_dashboard_user() from public,anon;
grant execute on function public.is_legacy_dashboard_user() to authenticated;
