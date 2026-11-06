-- Hosted defaults granted broader privileges than the reviewed client contract.
-- No rows or service-role privileges change.
revoke all on public.session_conversations from public, anon, authenticated;
grant select, insert, update on public.session_conversations to authenticated;
