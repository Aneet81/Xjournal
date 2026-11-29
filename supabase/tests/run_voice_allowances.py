#!/usr/bin/env python3
"""Fresh loopback-only PostgreSQL from existing cached binaries; no hosted credentials/data.
Focused voice lifecycle test; excludes vector/embedding extension. Requires --disposable and existing binaries; no download or hosted access.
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
   continue
  sql('begin;'+file.read_text()+';commit;')
 print('PASS voice-policy migration chain (embedding extension excluded)')
 print(sql((root/'supabase/tests/durable_journal_services.sql').read_text()).strip())
 print(sql((root/'supabase/tests/voice_allowances.sql').read_text()).strip())

 # Real concurrent transactions: settlement owns the SAME lock as new reservations.
 sql("insert into auth.users values(md5('race-a')::uuid,'race-a@example.invalid',now()),(md5('race-b')::uuid,'race-b@example.invalid',now());insert into auth.sessions values(md5('race-login-a')::uuid,md5('race-a')::uuid,null),(md5('race-login-b')::uuid,md5('race-b')::uuid,null);insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id) select md5('race-'||x)::uuid,true,1439,'UTC',1200,current_date,1,now(),md5('race-consent-'||x)::uuid from unnest(array['a','b']) x;update journal_private.service_control set allow_new=true;update journal_private.talk_voice_limits set owner_seconds=600,global_seconds=600;select public.touch_journal_service(md5('race-primary-a')::uuid,'supervisor','a');select public.touch_journal_service(md5('race-primary-b')::uuid,'supervisor','b');select public.touch_journal_service(md5('race-watchdog')::uuid,'watchdog','c');select public.begin_journal_call(md5('race-a')::uuid,md5('race-talk-a')::uuid,md5('race-login-a')::uuid,md5('race-consent-a')::uuid,md5('race-primary-a')::uuid,repeat('a',64),false);update journal_private.call_controls set provider_id='race_synthetic' where user_id=md5('race-a')::uuid;")
 def wait_lock(granted):
  until=time.monotonic()+10
  while time.monotonic()<until:
   if sql("select exists(select 1 from pg_locks where locktype='advisory' and objid=6190421 and granted="+('true' if granted else 'false')+");").strip()=='t':return
   time.sleep(.01)
  raise RuntimeError('Expected actual budget lock state not observed')
 with ThreadPoolExecutor(max_workers=2) as pool:
  first=pool.submit(sql,"begin;select pg_advisory_xact_lock(6190421);select public.record_journal_call_terminal(md5('race-a')::uuid,md5('race-talk-a')::uuid,'race_synthetic',10);select pg_sleep(2);commit;")
  wait_lock(True)
  second=pool.submit(sql,"select public.begin_journal_call(md5('race-b')::uuid,md5('race-talk-b')::uuid,md5('race-login-b')::uuid,md5('race-consent-b')::uuid,md5('race-primary-b')::uuid,repeat('b',64),false);")
  wait_lock(False);first.result();result=json.loads(second.result().strip())
 assert result['voice_reservation'] and int(sql("select reserved_seconds from journal_private.talk_voice_reservations where owner_id=md5('race-b')::uuid;").strip())<=590
 print('PASS actual competing controllers serialize final settlement and global reservation')

finally:
 if process is not None:
  process.terminate()
  try:process.wait(timeout=10)
  except subprocess.TimeoutExpired:process.kill();process.wait(timeout=10)
 log.close()
 print('Retained synthetic evidence:',work)
