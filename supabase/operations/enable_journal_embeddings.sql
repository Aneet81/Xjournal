-- OPERATOR ONLY after separately approved migration + worker deployment (verify_jwt=false).
-- Existing HWMT_RUNNER_SECRET must match Vault hwmt_runner_secret; OPENAI_EMBEDDING is Edge-only.
-- No backfill: only save events / missing work since the migration's prospective cutoff.
begin;
do $$begin
 if not exists(select 1 from vault.secrets where name='hwmt_runner_secret') then raise exception 'Scheduler credential missing';end if;
 if to_regclass('journal_internal.account_deletions') is null or to_regclass('journal_internal.day_deletions') is null then raise exception 'Privacy prerequisites missing';end if;
end$$;
update journal_internal.embedding_control set enabled=true;
select cron.schedule('journal-embedding-runner','* * * * *',$job$
 select net.http_post(
 url:='https://jkftnlojybmfasszikbx.supabase.co/functions/v1/journal-embedding',
 headers:=jsonb_build_object('Content-Type','application/json','x-hwmt-runner-secret',
 (select decrypted_secret from vault.decrypted_secrets where name='hwmt_runner_secret')),
 body:='{}'::jsonb,timeout_milliseconds:=65000);
$job$);
commit;
