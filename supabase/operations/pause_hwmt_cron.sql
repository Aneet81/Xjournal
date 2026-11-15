-- Non-destructive operator pause. Preserve all settings, jobs, source links and findings.
select cron.unschedule('journal-hwmt-runner');
-- Disable per-owner enabled flags through Settings where possible. Pausing cron alone
-- does not retract an HTTP request already sent or a provider operation already running.
