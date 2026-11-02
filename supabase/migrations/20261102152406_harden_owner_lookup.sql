-- The privileged allowlist lookup is not a public RPC. The public wrapper is invoker-only.
alter function public.is_journal_owner() set schema journal_private;
grant usage on schema journal_private to authenticated;
revoke all on function journal_private.is_journal_owner() from public, anon;
grant execute on function journal_private.is_journal_owner() to authenticated;
create function public.is_journal_owner() returns boolean
language sql stable security invoker set search_path = '' as $$
 select journal_private.is_journal_owner()
$$;
revoke all on function public.is_journal_owner() from public, anon;
grant execute on function public.is_journal_owner() to authenticated;
create index daily_findings_day on public.daily_findings(user_id,day_key);
create index contributions_day on public.journal_contributions(user_id,day_key);
create index fragments_conversation on public.transcript_fragments(user_id,conversation_key);
