#!/usr/bin/env python3
"""Synthetic-only PostgreSQL/GoTrue/PostgREST gate (always a new target database). Never accepts a remote URL.
Uses existing native binaries; no download/install, existing target database, cloud CLI or real key.
Private fixture/logs remain under the new marked /tmp root; owned services always stop.
"""
import argparse,re,base64,hashlib,hmac,json,os,secrets,socket,subprocess,tempfile,time,urllib.request,urllib.error
from pathlib import Path
ROOT=Path(__file__).resolve().parents[3]
def require(ok,message):
 if not ok:raise RuntimeError(message)
def free_port():
 with socket.socket() as s:s.bind(('127.0.0.1',0));return s.getsockname()[1]
def main():
 p=argparse.ArgumentParser();p.add_argument('--disposable',action='store_true');p.add_argument('--binary-root',type=Path,required=True);p.add_argument('--seed-status',type=Path);a=p.parse_args();require(a.disposable,'Explicit disposable confirmation required')
 bins={}
 for name,pattern in {'postgres':'postgres/**/bin/postgres','initdb':'postgres/**/bin/initdb','psql':'postgres/**/bin/psql','auth':'auth/**/bin/.auth-wrapped','rest':'postgrest/**/bin/postgrest'}.items():
  matches=list(a.binary_root.glob(pattern));require(len(matches)==1,'Require exactly one approved cached binary for '+name);bins[name]=matches[0]
 require(all(v.is_file() and os.access(v,os.X_OK) for v in bins.values()),'Existing native binaries required')
 root=Path(tempfile.mkdtemp(prefix='journal-gateway-auth-sql-',dir='/tmp'));root.chmod(0o700);(root/'.journal-disposable-test').write_text('Owned synthetic-only gateway session SQL gate\n')
 password=secrets.token_hex(32);jwt_secret=secrets.token_hex(32);pw=root/'pg-password';pw.write_text(password);pw.chmod(0o600)
 ports={name:free_port() for name in ['db','auth','rest']};processes=[];logs=[]
 env={'PATH':os.environ['PATH'],'HOME':str(root),'TMPDIR':str(root),'NO_PROXY':'127.0.0.1,localhost,::1','HTTP_PROXY':'http://127.0.0.1:9','HTTPS_PROXY':'http://127.0.0.1:9'}
 seed=None;seed_data=None
 if a.seed_status:
  require(a.seed_status.resolve().is_relative_to(Path('/tmp').resolve()),'Seed status must be local temporary fixture')
  from urllib.parse import urlsplit,unquote
  seed=json.loads(a.seed_status.read_text());project=Path(seed['identity']['project_root']).resolve();identity=seed['identity']['id']
  require(seed['runtime']=='native' and project.is_relative_to(Path('/tmp').resolve()) and (project/'.journal-disposable-test').is_file(),'Marked native synthetic seed required')
  require(len(identity)==64 and all(c in '0123456789abcdef' for c in identity),'Invalid seed identity')
  choices=list((a.binary_root.parents[2]/'stacks'/identity).glob('data/*/data/PG_VERSION'));require(len(choices)==1,'One initialized seed cluster required');seed_data=choices[0].parent.resolve();require(seed_data.is_relative_to((a.binary_root.parents[2]/'stacks').resolve()) and seed_data.is_relative_to(Path('/tmp').resolve()),'Seed data must remain in temporary native cache')
  require(not any((seed_data/x).exists() for x in ['postmaster.pid','standby.signal','recovery.signal']),'Never interrupt a running/recovery seed cluster')
  require(subprocess.run(['pgrep','-x','postgres'],capture_output=True).returncode==1,'Require all prior PostgreSQL processes stopped')
  u=urlsplit(seed['env']['DB_URL']);require(u.hostname in ('localhost','127.0.0.1','::1') and u.path=='/postgres' and u.username=='postgres' and u.scheme in ('postgresql','postgres'),'Loopback postgres seed only')
 pg=dict(env,PGHOST='127.0.0.1',PGPORT=str(ports['db']),PGUSER='postgres',PGPASSWORD=password,PGDATABASE='postgres',PGCONNECT_TIMEOUT='3',PSQL_HISTORY='/dev/null')
 def sql(text):
  r=subprocess.run([str(bins['psql']),'--no-psqlrc','-qAt','-v','ON_ERROR_STOP=1'],input=text,text=True,capture_output=True,env=pg,timeout=30)
  if r.returncode:(root/'sql-error.log').write_text(r.stderr);raise RuntimeError('Local SQL failed; private error log retained')
  return r.stdout.strip()
 def start(name,command,variables):
  log=open(root/(name+'.log'),'w');os.chmod(log.name,0o600);logs.append(log);process=subprocess.Popen(command,env=variables,stdout=log,stderr=log);processes.append(process);return process
 def wait_http(url):
  for _ in range(150):
   try:
    with urllib.request.urlopen(url,timeout=.2) as r:
     if r.status==200:return
   except Exception:time.sleep(.1)
  raise RuntimeError('Owned local service failed health check; private logs retained')
 def jwt(role):
  encode=lambda d:base64.urlsafe_b64encode(json.dumps(d,separators=(',',':')).encode()).decode().rstrip('=')
  value=encode({'alg':'HS256','typ':'JWT'})+'.'+encode({'role':role,'iss':'supabase','iat':int(time.time()),'exp':int(time.time())+3600})
  return value+'.'+base64.urlsafe_b64encode(hmac.new(jwt_secret.encode(),value.encode(),hashlib.sha256).digest()).decode().rstrip('=')
 def request(base,path,body=None,token=None,method=None):
  data=json.dumps(body).encode() if body is not None else None;headers={'Content-Type':'application/json'}
  if token:headers['Authorization']='Bearer '+token
  req=urllib.request.Request(base+path,data=data,headers=headers,method=method)
  try:
   with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req,timeout=10) as r:return r.status,json.loads(r.read() or b'null')
  except urllib.error.HTTPError as e:return e.code,json.loads(e.read() or b'null')
 try:
  if seed is None:
   r=subprocess.run([str(bins['initdb']),'-D',str(root/'db'),'-U','postgres','--pwfile',str(pw),'--auth=scram-sha-256','--no-instructions'],env=env,capture_output=True,text=True,timeout=30)
   (root/'initdb.log').write_text(r.stdout+r.stderr);require(r.returncode==0,'Owned initdb failed; private log retained')
  else:
   pg['PGUSER']=unquote(u.username or 'postgres');pg['PGPASSWORD']=unquote(u.password or '')
  data=seed_data if seed_data else root/'db'
  hba=root/'pg_hba.conf';hba.write_text('local all all scram-sha-256\nhost all all 127.0.0.1/32 scram-sha-256\n');hba.chmod(0o600)
  start('postgres',[str(bins['postgres']),'-D',str(data),'-h','127.0.0.1','-p',str(ports['db']),'-k',str(root),'-c','shared_preload_libraries=','-c','archive_mode=off','-c','hba_file='+str(hba)],env)
  for _ in range(100):
   try:
    if sql('select 1')=='1':break
   except RuntimeError:time.sleep(.1)
  else:raise RuntimeError('Owned PostgreSQL unavailable')
  require(Path(sql("select current_setting('data_directory')")).resolve()==data.resolve(),'Wrong PostgreSQL data directory')
  seed_fingerprint=None
  if seed:
   require(sql("select count(*) from auth.users where email is null or email !~ '^journal-(owner|other)-[a-f0-9]{12}@example[.]invalid$'")=='0','Seed contains non-synthetic Auth users')
   seed_fingerprint=sql("select md5(coalesce(jsonb_agg(to_jsonb(u) order by id)::text,'')) from auth.users u")
  tag=secrets.token_hex(6);database='gateway_session_'+tag;auth_role='gateway_auth_'+tag;rest_role='gateway_rest_'+tag
  sql(f"CREATE DATABASE {database};CREATE ROLE {auth_role} LOGIN PASSWORD '{password}';CREATE ROLE {rest_role} NOINHERIT LOGIN PASSWORD '{password}';")
  pg['PGDATABASE']=database
  require(sql('select current_database()')==database,'Wrong isolated target database')
  sql(f"GRANT {auth_role} TO {pg['PGUSER']} WITH SET TRUE, INHERIT TRUE;CREATE SCHEMA auth AUTHORIZATION {auth_role};GRANT CREATE ON DATABASE {database} TO {auth_role};ALTER ROLE {auth_role} SET search_path TO auth,public;DO $$BEGIN IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN;END IF;IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN;END IF;IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS;END IF;END$$;GRANT anon,authenticated,service_role TO {rest_role};GRANT USAGE ON SCHEMA public TO anon,authenticated,service_role;")
  auth=f"http://127.0.0.1:{ports['auth']}";rest=f"http://127.0.0.1:{ports['rest']}"
  authenv=dict(env,GOTRUE_DB_DRIVER='postgres',GOTRUE_DB_DATABASE_URL=f"postgresql://{auth_role}:{password}@127.0.0.1:{ports['db']}/{database}?sslmode=disable",GOTRUE_DB_NAMESPACE='auth',GOTRUE_JWT_SECRET=jwt_secret,GOTRUE_JWT_EXP='3600',GOTRUE_JWT_AUD='authenticated',GOTRUE_JWT_ADMIN_ROLES='service_role',GOTRUE_JWT_DEFAULT_GROUP_NAME='authenticated',GOTRUE_SITE_URL=auth,API_EXTERNAL_URL=auth,GOTRUE_API_HOST='127.0.0.1',GOTRUE_API_PORT=str(ports['auth']),GOTRUE_MAILER_AUTOCONFIRM='true',GOTRUE_DISABLE_SIGNUP='false',GOTRUE_EXTERNAL_EMAIL_ENABLED='true')
  migration=subprocess.run([str(bins['auth']),'migrate'],env=authenv,capture_output=True,text=True,timeout=30);(root/'auth-migration.log').write_text(migration.stdout+migration.stderr);require(migration.returncode==0,'Owned Auth migrations failed; private log retained')
  start('auth',[str(bins['auth']),'serve'],authenv);wait_http(auth+'/health')
  require(sql('select count(*) from auth.users')=='0','Fresh Auth must contain no existing users')
  suffix=secrets.token_hex(6);users=[]
  for kind in ['owner','other']:
   email=f'journal-{kind}-{suffix}@example.invalid';code,user=request(auth,'/admin/users',{'email':email,'password':password,'email_confirm':True},jwt('service_role'));require(code==200,'Synthetic Auth admin create failed')
   code,session=request(auth,'/token?grant_type=password',{'email':email,'password':password});require(code==200,'Synthetic Auth password sign-in failed');users.append({'id':user['id'],'email':email,'session':session})
  # Use the actual Auth helpers supplied by the native migrations; never replace them.
  require(sql("select to_regprocedure('auth.jwt()') is not null and to_regprocedure('auth.uid()') is not null")=='t','Actual Auth JWT helpers required')
  # Reuse exact owner function DDL/hardening from the app migrations, with synthetic emails only.
  owner_source=(ROOT/'supabase/migrations/20261102152129_owner_journal_backend.sql').read_text()
  owner_function=re.search(r'create function public\.is_journal_owner\(\).*?\$\$;',owner_source,re.S).group(0)
  owner_table=re.search(r'create table journal_private\.owner_emails.*?;',owner_source,re.S).group(0)
  sql("CREATE SCHEMA journal_private;"+owner_table+"REVOKE ALL ON journal_private.owner_emails FROM public,anon,authenticated;"+owner_function)
  hardening=(ROOT/'supabase/migrations/20261102152406_harden_owner_lookup.sql').read_text().split('create index',1)[0];sql(hardening)
  require(re.fullmatch(r'journal-owner-[a-f0-9]{12}@example[.]invalid',users[0]['email']) is not None,'Synthetic allowlist only')
  sql("INSERT INTO journal_private.owner_emails VALUES('"+users[0]['email']+"');")
  # Mirror hosted postgres: BYPASSRLS without superuser, against RLS-enabled Auth tables.
  definer_role='gateway_definer_'+tag
  sql(f"CREATE ROLE {definer_role} NOLOGIN NOSUPERUSER BYPASSRLS;GRANT {definer_role} TO {pg['PGUSER']} WITH SET TRUE;GRANT USAGE ON SCHEMA auth,public,journal_private TO {definer_role};GRANT CREATE ON SCHEMA public,journal_private TO {definer_role};GRANT SELECT ON auth.users,auth.sessions,journal_private.owner_emails TO {definer_role};ALTER TABLE auth.users ENABLE ROW LEVEL SECURITY;ALTER TABLE auth.sessions ENABLE ROW LEVEL SECURITY;ALTER FUNCTION public.is_journal_owner() OWNER TO {definer_role};ALTER FUNCTION journal_private.is_journal_owner() OWNER TO {definer_role};")
  # Hosted public-schema function defaults also grant execute to service_role.
  sql(f"ALTER DEFAULT PRIVILEGES FOR ROLE {definer_role} IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO anon,authenticated,service_role;")
  sql(f"SET ROLE {definer_role};"+(ROOT/'server/live-gateway/sql/session_access_candidate.sql').read_text()+"RESET ROLE;")
  require(sql(f"select not rolsuper and rolbypassrls from pg_roles where rolname='{definer_role}'")=='t','Hosted-style definer role required')
  print('PASS non-superuser BYPASSRLS definer with RLS-enabled Auth tables')
  restenv=dict(env,PGRST_DB_URI=f"postgresql://{rest_role}:{password}@127.0.0.1:{ports['db']}/{database}?sslmode=disable",PGRST_DB_SCHEMAS='public',PGRST_DB_ANON_ROLE='anon',PGRST_JWT_SECRET=jwt_secret,PGRST_SERVER_HOST='127.0.0.1',PGRST_SERVER_PORT=str(ports['rest']))
  start('rest',[str(bins['rest'])],restenv);wait_http(rest+'/')
  fixture={'auth':auth,'rest':rest,'adminToken':jwt('service_role'),'jwtSecret':jwt_secret,'password':password,'users':users,'dbPort':ports['db'],'root':str(root)}
  file=root/'fixture.json';file.write_text(json.dumps(fixture));file.chmod(0o600)
  require(sql("select has_function_privilege('authenticated','public.journal_gateway_access()','EXECUTE') and not has_function_privilege('anon','public.journal_gateway_access()','EXECUTE') and not has_function_privilege('service_role','public.journal_gateway_access()','EXECUTE') and not has_function_privilege('service_role','journal_private.gateway_session_access()','EXECUTE') and not has_function_privilege('authenticated','journal_private.gateway_session_access()','EXECUTE') and not has_table_privilege('authenticated','auth.sessions','SELECT')")=='t','RPC least-privilege gate failed')
  require(sql(f"select count(*)=2 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where (n.nspname,p.proname) in (('journal_private','gateway_session_access'),('public','journal_gateway_access')) and p.prosecdef and p.provolatile='s' and p.proowner='{definer_role}'::regrole and p.proconfig @> array['search_path=\"\"']")=='t','Definer owner/search-path gate failed')
  print('PASS actual RPC grants and no direct authenticated Auth-session reads')
  token=users[0]['session']['access_token'];claims=json.loads(base64.urlsafe_b64decode(token.split('.')[1]+'==='));sid=claims['session_id']
  code,grant=request(rest,'/rpc/journal_gateway_access',{},token);require(code==200 and grant['expiresAt']==claims['exp']*1000,'JWT expiry clamp failed')
  sql("update auth.sessions set not_after=now()+interval '2 minutes' where id='"+sid+"'")
  code,limited=request(rest,'/rpc/journal_gateway_access',{},token);require(code==200 and limited['expiresAt']<grant['expiresAt'],'Session not_after clamp failed')
  sql("update auth.sessions set not_after=now()-interval '1 second' where id='"+sid+"'")
  code,expired=request(rest,'/rpc/journal_gateway_access',{},token);require(code==200 and expired is None,'Expired session accepted')
  sql("update auth.sessions set not_after=null where id='"+sid+"'")
  print('PASS real JWT and Auth-session expiry boundaries')
  # Node uses the actual production Auth adapter/gateway with loopback-mapped HTTP and a synthetic provider.
  r=subprocess.run([os.environ.get('JOURNAL_NODE_BINARY','node'),str(ROOT/'server/live-gateway/tests/local_session_checks.mjs'),str(file)],env=env,capture_output=True,text=True,timeout=60)
  (root/'checks.log').write_text(r.stdout+r.stderr);require(r.returncode==0,'Local lifecycle checks failed; private log retained')
  print(r.stdout.strip())
  if seed_fingerprint:
   pg['PGDATABASE']='postgres';require(sql("select md5(coalesce(jsonb_agg(to_jsonb(u) order by id)::text,'')) from auth.users u")==seed_fingerprint,'Original seed Auth rows changed');print('PASS original marked seed Auth rows unchanged')
  report={'root':str(root),'postgresVersion':subprocess.check_output([str(bins['postgres']),'--version'],text=True).strip(),'binarySHA256':{k:hashlib.sha256(v.read_bytes()).hexdigest() for k,v in bins.items()},'database':database,'seedUsed':bool(seed),'definerModel':'NOSUPERUSER BYPASSRLS; Auth users/sessions RLS enabled','authVersion':request(auth,'/health',method='GET')[1].get('version'),'postgrestVersion':subprocess.check_output([str(bins['rest']),'--version'],text=True).strip(),'ownerMigrationSHA256':hashlib.sha256(owner_source.encode()).hexdigest(),'harnessSHA256':hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),'nodeChecksSHA256':hashlib.sha256((ROOT/'server/live-gateway/tests/local_session_checks.mjs').read_bytes()).hexdigest(),'ownerHardeningSHA256':hashlib.sha256(hardening.encode()).hexdigest(),'sqlSHA256':hashlib.sha256((ROOT/'server/live-gateway/sql/session_access_candidate.sql').read_bytes()).hexdigest(),'status':'passed'}
  (root/'report.json').write_text(json.dumps(report,indent=2));print('Private local evidence:',root/'report.json')
 finally:
  for process in reversed(processes):
   if process.poll() is None:
    process.terminate()
    try:process.wait(timeout=8)
    except subprocess.TimeoutExpired:process.kill();process.wait()
  for log in logs:log.close()
  if 'report' in locals():
   report['ownedServicesStopped']=all(process.poll() is not None for process in processes);(root/'report.json').write_text(json.dumps(report,indent=2))
  print('Owned local services stopped; private synthetic fixture retained:',root)
if __name__=='__main__':main()
