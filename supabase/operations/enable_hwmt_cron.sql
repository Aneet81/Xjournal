-- Operator-only activation after migrations, worker deployment and secret verification.
-- Create the same random HWMT_RUNNER_SECRET in Edge Function secrets and Vault under
-- hwmt_runner_secret, using private tooling. Do not paste secret values in this file.
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
do $$begin
 if not exists(select 1 from vault.secrets where name='hwmt_runner_secret') then raise exception 'Runner secret is not configured';end if;
end $$;
select cron.schedule('journal-hwmt-runner','* * * * *',$job$
 select net.http_post(
  url:='https://jkftnlojybmfasszikbx.supabase.co/functions/v1/hwmt-runner',
  headers:=jsonb_build_object('Content-Type','application/json','x-hwmt-runner-secret',
   (select decrypted_secret from vault.decrypted_secrets where name='hwmt_runner_secret')),
  body:='{}'::jsonb,timeout_milliseconds:=65000);
$job$);
-- Re-running cron.schedule with this name replaces that job; it does not add another.
