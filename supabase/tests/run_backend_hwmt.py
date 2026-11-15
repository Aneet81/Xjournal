#!/usr/bin/env python3
"""Disposable local PostgreSQL/PostgREST only; synthetic fixtures and JWTs, no paid requests."""
from pathlib import Path
import subprocess,os
root=Path(__file__).resolve().parents[2]
import argparse
p=argparse.ArgumentParser();p.add_argument('--pg-bin',required=True);p.add_argument('--postgrest',required=True);p.add_argument('--node',required=True);p.add_argument('--workdir',required=True);p.add_argument('--real-model',action='store_true',help='Explicit paid synthetic OpenAI test; requires OPENAI_API_KEY');options=p.parse_args()
bin=Path(options.pg_bin)
work=Path(options.workdir);assert not work.exists(), 'Use a new empty disposable directory';work.mkdir(mode=0o700,parents=True)
if not (work/'data').exists():subprocess.run([str(bin/'initdb'),'-D',str(work/'data'),'-A','trust','--no-locale','-U','postgres'],check=True,stdout=(work/'init.log').open('w'),stderr=subprocess.STDOUT)
subprocess.run([str(bin/'pg_ctl'),'-D',str(work/'data'),'-l',str(work/'server.log'),'-o',f'-p 55483 -k {work}', 'start'],check=True,stdout=(work/'start.log').open('w'),stderr=subprocess.STDOUT)
args=[str(bin/'psql'),'-h',str(work),'-p','55483','-U','postgres','-d','postgres','-X','-v','ON_ERROR_STOP=1']
def sql(text):subprocess.run(args,input=text,text=True,check=True,stdout=(work/'sql.log').open('a'),stderr=subprocess.STDOUT)
try:
 sql('create role anon;create role authenticated;create role service_role bypassrls;create schema auth;create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);create function auth.uid() returns uuid language sql stable as $$ select (nullif(current_setting(\'request.jwt.claims\',true),\'\')::jsonb->>\'sub\')::uuid $$; grant usage on schema auth,public to authenticated,anon,service_role;')
 for file in sorted((root/'supabase/migrations').glob('*.sql')):sql('begin;'+file.read_text()+';commit;')
 print('MIGRATIONS PASS')
 sql((root/'supabase/tests/backend_hwmt.sql').read_text())
 sql((root/'supabase/tests/backend_hwmt_readiness.sql').read_text())
 print('SQL TESTS PASS (including interrupted recovery readiness)')
 import json,base64,hmac,hashlib,time
 fixture=(root/'supabase/tests/backend_hwmt.sql').read_text().split('do $$declare')[0].replace('begin;','')
 sql(fixture)
 secret='synthetic-local-only-key-at-least-32-bytes'
 encode=lambda v:base64.urlsafe_b64encode(json.dumps(v,separators=(',',':')).encode()).decode().rstrip('=')
 unsigned=encode({'alg':'HS256','typ':'JWT'})+'.'+encode({'role':'service_role','exp':int(time.time())+600})
 token=unsigned+'.'+base64.urlsafe_b64encode(hmac.new(secret.encode(),unsigned.encode(),hashlib.sha256).digest()).decode().rstrip('=')
 rest=Path(options.postgrest)
 env=os.environ.copy();env.update(PGRST_DB_URI='postgresql://postgres@127.0.0.1:55483/postgres',PGRST_DB_SCHEMAS='public',PGRST_DB_ANON_ROLE='anon',PGRST_SERVER_HOST='127.0.0.1',PGRST_SERVER_PORT='55484',PGRST_JWT_SECRET=secret)
 process=subprocess.Popen([str(rest)],env=env,stdout=(work/'rest.log').open('w'),stderr=subprocess.STDOUT)
 try:
  import urllib.request
  for _ in range(50):
   try:urllib.request.urlopen('http://127.0.0.1:55484',timeout=1);break
   except Exception:time.sleep(.1)
  env.update(HWMT_TEST_REAL_OPENAI='1' if options.real_model else '0',HWMT_TEST_USAGE_FILE=str(work/'provider-usage.json'),HWMT_TEST_REST='http://127.0.0.1:55484',HWMT_TEST_JWT=token,HWMT_TEST_FIXTURE=str(work/'result.json'),HWMT_TEST_PSQL=str(bin/'psql'),HWMT_TEST_PGSOCKET=str(work))
  subprocess.run([options.node,str(root/'supabase/tests/backend_hwmt_rest.mjs')],env=env,check=True)
 finally:process.terminate();process.wait(timeout=10)

finally:subprocess.run([str(bin/'pg_ctl'),'-D',str(work/'data'),'stop','-m','fast'],stdout=(work/'stop.log').open('w'),stderr=subprocess.STDOUT)
