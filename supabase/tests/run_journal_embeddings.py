#!/usr/bin/env python3
"""Fresh loopback-only PostgreSQL from existing cached binaries; no hosted credentials/data.
Requires --disposable and a binary directory; retains evidence, stops only its own process.
"""
import argparse,json,os,socket,subprocess,tempfile,time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--disposable',action='store_true');p.add_argument('--bin',type=Path,required=True);a=p.parse_args()
if not a.disposable:raise SystemExit('Explicit disposable confirmation required')
root=Path(__file__).resolve().parents[2]
binary=a.bin.resolve()
for name in ['initdb','postgres','psql']:
 if not (binary/name).is_file():raise SystemExit('Missing cached PostgreSQL binary')
work=Path(tempfile.mkdtemp(prefix='xjournal-embedding-sql-',dir='/private/tmp'));work.chmod(0o700)
(work/'.journal-disposable-test').write_text('Embedding synthetic tests only')
with socket.socket() as s:s.bind(('127.0.0.1',0));port=s.getsockname()[1]
env=dict(os.environ,PGHOST='127.0.0.1',PGPORT=str(port),PGUSER=os.environ.get('USER','aneetkc'),PGDATABASE='postgres',PGCONNECT_TIMEOUT='2',PSQL_HISTORY='/dev/null')
def command(args,**kwargs):
 return subprocess.run(args,capture_output=True,text=True,check=True,env=env,**kwargs)
def sql(body):
 try:return command([str(binary/'psql'),'-XqAt','-v','ON_ERROR_STOP=1'],input=body,timeout=90).stdout
 except subprocess.CalledProcessError as e:
  (work/'sql-error.log').write_text(e.stderr);raise RuntimeError('SQL failed: '+e.stderr[-2500:]) from None
log=(work/'postgres.log').open('w');process=None
try:
 command([str(binary/'initdb'),'-D',str(work/'data'),'--auth=trust','--no-locale','--encoding=UTF8'],timeout=30)
 process=subprocess.Popen([str(binary/'postgres'),'-D',str(work/'data'),'-h','127.0.0.1','-p',str(port),'-k',str(work),'-c','shared_preload_libraries='],env=env,stdout=log,stderr=log)
 for _ in range(100):
  try:
   if sql('select 1').strip()=='1':break
  except RuntimeError:time.sleep(.1)
 else:raise RuntimeError('Owned server did not start')
 sql("create role anon;create role authenticated;create role service_role bypassrls;create schema extensions;create schema auth;create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);create table auth.sessions(id uuid primary key,user_id uuid references auth.users(id),not_after timestamptz);create function auth.uid() returns uuid language sql stable as $$select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$;create function auth.jwt() returns jsonb language sql stable as $$select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;grant usage on schema auth,public to anon,authenticated,service_role;")
 for file in sorted((root/'supabase/migrations').glob('*.sql')):
  if file.name.endswith('_journal_embedding_pipeline.sql'):
   # Existing hosted privacy baseline is not tracked in the migration directory. Empty shapes only.
   sql("create table journal_internal.account_deletions(user_id uuid primary key);create table journal_internal.day_deletions(user_id uuid,day_key date,deleted boolean,generation bigint,request_id uuid,primary key(user_id,day_key));grant select on journal_internal.account_deletions,journal_internal.day_deletions to service_role;")
  sql('begin;'+file.read_text()+';commit;')
 print('PASS full tracked migration chain on fresh PostgreSQL')
 sql("alter table public.hwmt_backend_jobs add column deletion_generation bigint not null default 0;grant select,update on public.session_conversations to service_role;create or replace function journal_internal.hwmt_lock_sources(p_owner uuid,p_day date) returns void language plpgsql security invoker set search_path='' as $$begin perform 1 from public.session_conversations where user_id=p_owner and day_key=p_day for share;end$$;create or replace function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) returns boolean language sql as $$select false$$;revoke all on function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) from public,anon,authenticated;grant execute on function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) to service_role;grant usage on schema journal_internal to service_role;")
 sql((root/'supabase/tests/fixtures/hwmt_privacy_baseline.sql').read_text())
 sql((root/'supabase/operations/hwmt_original_sources.sql').read_text())
 sql((root/'supabase/operations/hwmt_fairness_capacity.sql').read_text())
 print('PASS deployed HWMT source and fairness definitions on synthetic privacy baseline')
 print(sql((root/'supabase/tests/journal_embeddings.sql').read_text()).strip())
 for name in ['ai_sharing_consent.sql','entry_deletion_boundaries.sql','verified_email_embeddings.sql','unified_workflow_recovery.sql','shared_text_request_admission.sql','durable_journal_services.sql']:
  sql((root/'supabase/tests'/name).read_text());print('PASS existing regression '+name)
 print(sql("select 'PASS service claim/reconcile access' where true;set role service_role;select public.reconcile_journal_embeddings();select public.claim_journal_embedding();reset role;"))
 print(sql("do $$begin if exists(select 1 from auth.users) or exists(select 1 from public.journal_entries) then raise exception 'Fixture survived rollback';end if;end$$;"))
 # Real concurrent service transactions, not merely repeated claims in one SQL block.
 sql("insert into auth.users values('33333333-3333-4333-8333-333333333333','concurrent@example.invalid',now());insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id) values('33333333-3333-4333-8333-333333333333',true,1439,'UTC',1200,'2000-01-01',1,now(),gen_random_uuid());update journal_internal.embedding_control set enabled=true;insert into public.journal_entries(user_id,record_key,day_key,payload) values('33333333-3333-4333-8333-333333333333','2000-01-01','2000-01-01','{\"journal\":\"Concurrent synthetic\"}');")
 def claim(_):
  output=sql("set role service_role;begin;select public.claim_journal_embedding();select pg_sleep(0.3);commit;")
  return [json.loads(line) for line in output.splitlines() if line.startswith('{')]
 with ThreadPoolExecutor(max_workers=2) as pool:claims=list(pool.map(claim,range(2)))
 jobs=[job for group in claims for job in group]
 if len(jobs)!=1:raise RuntimeError('Concurrent workers duplicated a lease')
 lease=jobs[0]['lease']
 sql("update public.journal_entries set payload='{\"journal\":\"Edited during provider work\"}',revision=revision+1;")
 if sql("set role service_role;select public.journal_embedding_current('33333333-3333-4333-8333-333333333333','2000-01-01','"+lease+"');").strip()!='f':raise RuntimeError('Late concurrent source admitted')
 # Real competing shared text acquisitions use the same per-user durable row.
 sql("insert into auth.sessions values('44444444-4444-4444-8444-444444444444','33333333-3333-4333-8333-333333333333',null);")
 def text_claim(_):
  return sql("set role service_role;begin;select public.acquire_journal_ai_request('33333333-3333-4333-8333-333333333333','44444444-4444-4444-8444-444444444444',(select ai_consent_id from public.hwmt_backend_settings where user_id='33333333-3333-4333-8333-333333333333'));select pg_sleep(0.2);commit;").strip()
 with ThreadPoolExecutor(max_workers=2) as pool:text_claims=list(pool.map(text_claim,range(2)))
 if sum(bool(result) for result in text_claims)!=1:raise RuntimeError('Concurrent text requests duplicated admission')
 print('PASS two concurrent shared text request acquisitions')
 # Exclusive pause waits for an already-admitted shared-lock transaction to finish.
 gate=subprocess.Popen([str(binary/'psql'),'-XqAt','-v','ON_ERROR_STOP=1'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env)
 gate.stdin.write("begin;select pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));select pg_sleep(0.7);commit;");gate.stdin.close()
 time.sleep(.2);start=time.monotonic()
 sql("begin;select pg_advisory_xact_lock(hashtextextended('xjournal_privacy_writes',0));update journal_internal.embedding_control set enabled=false;commit;")
 elapsed=time.monotonic()-start
 gate.wait(timeout=5)
 if gate.returncode or elapsed<.3:raise RuntimeError('Pause failed to drain shared checkpoint')
 print('PASS two concurrent service claims, late-source rejection and serialized pause')
 integration_env=dict(env,JOURNAL_DISPOSABLE_SQL='1',JOURNAL_DISPOSABLE_DIR=str(work),PSQL_BINARY=str(binary/'psql'),JOURNAL_LONG_TEST_MS=os.environ.get('JOURNAL_LONG_TEST_MS','0'))
 integration=subprocess.run(['node','--test',str(root/'server/live-gateway/durable-services.integration.test.mjs')],capture_output=True,text=True,env=integration_env,timeout=230)
 (work/'durable-integration.log').write_text(integration.stdout+integration.stderr)
 if integration.returncode:raise RuntimeError('Durable service integration failed: '+integration.stdout[-3000:]+integration.stderr[-1000:])
 print('PASS real SQL/Edge/worker/call-watchdog integration with synthetic provider; long wait ms='+integration_env['JOURNAL_LONG_TEST_MS'])
 (work/'report.json').write_text(json.dumps({'status':'passed','port':port,'providerCalls':0,'hostedChanges':False},indent=2))
finally:
 if process and process.poll() is None:
  process.terminate();process.wait(timeout=15)
 log.close();print('Retained synthetic evidence:',work)
