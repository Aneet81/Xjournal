#!/usr/bin/env python3
"""Existing cached PostgreSQL only; new database on a stopped, marked synthetic /tmp cluster.
No remote URL, downloads, production credentials or data. Retain private evidence; stop owned process.
"""
import argparse,hashlib,json,os,secrets,socket,subprocess,tempfile,time
from pathlib import Path
from urllib.parse import urlsplit,unquote
ROOT=Path(__file__).resolve().parents[2]
def need(ok,message):
 if not ok:raise RuntimeError(message)
p=argparse.ArgumentParser();p.add_argument('--disposable',action='store_true');p.add_argument('--seed-status',type=Path,required=True);p.add_argument('--binary-root',type=Path,required=True);a=p.parse_args()
need(a.disposable,'Explicit disposable confirmation required')
need(a.seed_status.resolve().is_relative_to(Path('/tmp').resolve()),'Temporary seed only')
seed=json.loads(a.seed_status.read_text());project=Path(seed['identity']['project_root']).resolve();identity=seed['identity']['id']
need(seed['runtime']=='native' and project.is_relative_to(Path('/tmp').resolve()) and (project/'.journal-disposable-test').is_file(),'Marked synthetic native seed required')
need(len(identity)==64 and all(c in '0123456789abcdef' for c in identity),'Invalid seed identity')
cache=a.binary_root.parents[2]/'stacks';paths=list((cache/identity).glob('data/*/data/PG_VERSION'));need(len(paths)==1,'One seed required');data=paths[0].parent.resolve()
need(data.is_relative_to(cache.resolve()) and data.is_relative_to(Path('/tmp').resolve()),'Temporary cache datadir required')
need(not any((data/x).exists() for x in ['postmaster.pid','standby.signal','recovery.signal']),'Never interrupt a running/recovery cluster')
need(subprocess.run(['pgrep','-x','postgres'],capture_output=True).returncode==1,'Prior PostgreSQL must be stopped')
bins={}
for k in ['postgres','psql']:
 matches=list(a.binary_root.glob('postgres/**/bin/'+k));need(len(matches)==1,'One existing binary required');bins[k]=matches[0]
u=urlsplit(seed['env']['DB_URL']);need(u.hostname in ['127.0.0.1','localhost','::1'] and u.username=='postgres' and u.path=='/postgres','Loopback seed only')
work=Path(tempfile.mkdtemp(prefix='journal-entry-delete-',dir='/tmp'));work.chmod(0o700);(work/'.journal-disposable-test').write_text('synthetic SQL gate')
with socket.socket() as s:s.bind(('127.0.0.1',0));port=s.getsockname()[1]
env={'PATH':os.environ['PATH'],'HOME':str(work),'TMPDIR':str(work)}
pg=dict(env,PGHOST='127.0.0.1',PGPORT=str(port),PGUSER='postgres',PGPASSWORD=unquote(u.password or ''),PGDATABASE='postgres',PGCONNECT_TIMEOUT='3',PSQL_HISTORY='/dev/null')
def sql(text):
 r=subprocess.run([str(bins['psql']),'-XqAt','-v','ON_ERROR_STOP=1'],input=text,text=True,capture_output=True,env=pg,timeout=60)
 if r.returncode:(work/'sql-error.log').write_text(r.stderr);raise RuntimeError('Isolated SQL failed; private log retained')
 return r.stdout.strip()
hba=work/'pg_hba.conf';hba.write_text('local all all scram-sha-256\nhost all all 127.0.0.1/32 scram-sha-256\n');hba.chmod(0o600)
log=(work/'postgres.log').open('w');process=None;report=None
try:
 process=subprocess.Popen([str(bins['postgres']),'-D',str(data),'-h','127.0.0.1','-p',str(port),'-k',str(work),'-c','shared_preload_libraries=','-c','archive_mode=off','-c','hba_file='+str(hba)],env=env,stdout=log,stderr=log)
 for _ in range(100):
  try:
   if sql('select 1')=='1':break
  except RuntimeError:time.sleep(.1)
 else:raise RuntimeError('Owned PostgreSQL unavailable')
 need(Path(sql("select current_setting('data_directory')")).resolve()==data,'Wrong cluster')
 need(sql("select count(*) from auth.users where email is null or email !~ '^journal-(owner|other)-[a-f0-9]{12}@example[.]invalid$'")=='0','Synthetic seed users required')
 before=sql("select md5(coalesce(jsonb_agg(to_jsonb(u) order by id)::text,'')) from auth.users u")
 database='entry_delete_'+secrets.token_hex(6);sql('create database '+database);pg['PGDATABASE']=database
 sql("create schema auth;create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);create function auth.uid() returns uuid language sql stable as $$select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$;create function auth.jwt() returns jsonb language sql stable as $$select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;grant usage on schema auth,public to anon,authenticated,service_role;")
 for file in sorted((ROOT/'supabase/migrations').glob('*.sql')):sql('begin;'+file.read_text()+';commit;')
 print('PASS all local migrations in new synthetic database')
 for name in ['entry_deletion_boundaries.sql']:
  sql((ROOT/'supabase/tests'/name).read_text());print('PASS '+name)
 sql("do $$begin if exists(select 1 from auth.users) or exists(select 1 from public.journal_entries) then raise exception 'Fixture rollback failed';end if;end $$;")
 pg['PGDATABASE']='postgres';need(sql("select md5(coalesce(jsonb_agg(to_jsonb(u) order by id)::text,'')) from auth.users u")==before,'Seed Auth changed')
 report={'status':'passed','database':database,'postgresVersion':subprocess.check_output([str(bins['postgres']),'--version'],text=True).strip(),'seedAuthUnchanged':True,'fixtureSHA256':hashlib.sha256((ROOT/'supabase/tests/entry_deletion_boundaries.sql').read_bytes()).hexdigest()}
finally:
 if process and process.poll() is None:
  process.terminate()
  try:process.wait(timeout=10)
  except subprocess.TimeoutExpired:process.kill();process.wait()
 log.close()
 if report:
  report['ownedServiceStopped']=process.poll() is not None;(work/'report.json').write_text(json.dumps(report,indent=2))
 print('Private isolated evidence retained:',work)
