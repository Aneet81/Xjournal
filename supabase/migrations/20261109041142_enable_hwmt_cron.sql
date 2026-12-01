-- Historical operator activation identity, deliberately not an activation runner.
-- This version already exists in production. The exact recorded operation remains
-- in supabase/operations/enable_hwmt_cron.sql; migration-history.json verifies its hash.
-- Fresh databases/previews must not schedule HTTP calls to the production project
-- or inherit operator secrets merely by applying migrations. Activate a scheduler
-- only through a separately reviewed operator deployment for that environment.
-- No live cron, extension, secret or migration-ledger record is changed here.
select true;
