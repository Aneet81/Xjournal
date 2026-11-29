-- Apply only after separately approved rollback and public-registration disable.
-- Keep the new dashboard deployed during SQL rollback (missing gate fails closed); restore old web build afterward.
-- No user/journal/consent/allowlist data is removed or rewritten.
create or replace function journal_private.is_journal_owner() returns boolean
language sql stable security definer set search_path = '' as $$
 select exists(select 1 from auth.users u join journal_private.owner_emails o
  on lower(u.email)=o.email where u.id=(select auth.uid()) and u.email_confirmed_at is not null)
$$;
revoke all on function journal_private.is_journal_owner() from public,anon;
grant execute on function journal_private.is_journal_owner() to authenticated;
drop function public.is_legacy_dashboard_user();
drop function journal_private.is_legacy_dashboard_user();
