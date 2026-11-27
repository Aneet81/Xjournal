-- Safe rollback: stop new admission and late publication; retain source journals, jobs and chunks.
begin;
-- Drain in-flight database checkpoints before pause returns.
select pg_advisory_xact_lock(hashtextextended('xjournal_privacy_writes',0));
update journal_internal.embedding_control set enabled=false;
select cron.unschedule(jobid) from cron.job where jobname='journal-embedding-runner';
commit;
