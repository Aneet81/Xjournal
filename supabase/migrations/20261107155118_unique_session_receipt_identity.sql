-- One completion receipt per owner/session, regardless of UUID letter casing.
-- No rows are rewritten or removed. Existing aliases make this fail atomically;
-- inspect and reconcile them explicitly instead of choosing a receipt silently.
alter table public.session_contributions
 add constraint session_contributions_owner_session_unique unique(user_id,session_key);
