#!/usr/bin/env python3
"""Explicit disposable-loopback session RPC gate. Never accepts hosted URLs or private journals."""
import argparse, concurrent.futures, copy, json, os, subprocess, time, urllib.error, urllib.parse, urllib.request, uuid
from pathlib import Path
if not __debug__:raise RuntimeError('Run without optimization; disposable-target assertions must remain enabled')
p=argparse.ArgumentParser();p.add_argument('--fixture',type=Path,required=True);p.add_argument('--status',type=Path,required=True);p.add_argument('--psql',type=Path,required=True);a=p.parse_args()
assert a.fixture.resolve().is_relative_to(Path('/tmp').resolve())
assert a.status.resolve().is_relative_to(Path('/tmp').resolve())
f=json.loads(a.fixture.read_text()); status=json.loads(a.status.read_text());config=status['env'];base=f['baseURL']
assert urllib.parse.urlsplit(base).hostname in ('localhost','127.0.0.1')
project=Path(status['identity']['project_root']).resolve();assert project.is_relative_to(Path('/tmp').resolve()) and (project/'.journal-disposable-test').is_file()
db=urllib.parse.urlsplit(config['DB_URL']);assert db.hostname=='127.0.0.1'
assert a.psql.resolve().is_relative_to(Path('/tmp').resolve())
env=dict(os.environ,PGHOST=db.hostname,PGPORT=str(db.port),PGUSER=db.username,PGPASSWORD=db.password,PGDATABASE=db.path[1:])
def sql(s):
 return subprocess.check_output([str(a.psql),'--no-psqlrc','-qAt','-v','ON_ERROR_STOP=1','-c',s],env=env,text=True).strip()
def http(path,body=None,auth=True):
 headers={'apikey':f['anonKey'],'Content-Type':'application/json'}
 if auth:headers['Authorization']='Bearer '+f['accessToken']
 req=urllib.request.Request(base+path,headers=headers,data=json.dumps(body).encode() if body is not None else None)
 try:
  with urllib.request.urlopen(req,timeout=15) as r:return r.status,json.load(r)
 except urllib.error.HTTPError as e:return e.code,json.load(e)
def checkpoint(s,revision):return http('/rest/v1/rpc/checkpoint_session_conversation',{'session_payload':s,'expected_revision':revision})
assert sql("select count(*) from auth.users where email is null or email !~ '^journal-(owner|other)-[a-f0-9]{12}@example[.]invalid$'")=='0','Not a synthetic-only Auth database'
raw=next(x for r in f['records'] if r['table']=='daily_conversations' for x in r['payload']['sessions'] if x.get('schemaVersion')==2)
s=copy.deepcopy(raw);s['schemaVersion']=3
for key in ['sourcePieces','sourceHashes','integrityWarning']:s.pop(key,None)
for turn in s['turns']:
 for key in ['sessionID','sourceEventIDs','changedAtRevision']:turn.pop(key,None)
sid=str(uuid.uuid4()).upper();s['conversationID']=sid;s['state']='capturing';s['revision']=1;s.pop('endedAt',None)
for i,t in enumerate(s['turns']):t['id']=sid+':turn-'+str(i);t['completion']='provisional'
code,receipt=checkpoint(s,0);assert code==200,(code,receipt)
assert checkpoint(s,0)==(code,receipt),'Lost acknowledgement replay differs'
# Hold this exact session lock in a separate connection; both HTTP clients must wait, then compete.
lockkey=f["ownerID"]+'turn_session'+sid.lower()
blocker=subprocess.Popen([str(a.psql),'--no-psqlrc','-qAt','-v','ON_ERROR_STOP=1','-c',"begin;select pg_advisory_xact_lock(hashtextextended('"+lockkey+"',0));select pg_sleep(3);commit;"],env=dict(env,PGAPPNAME='session_gate_lock'),stdout=subprocess.DEVNULL)
try:
 deadline=time.monotonic()+2
 while sql("select count(*) from pg_stat_activity where application_name='session_gate_lock' and state='active'")!='1':
  assert time.monotonic()<deadline;time.sleep(.01)
 x=copy.deepcopy(s);x['revision']=2;x['playback']['playedFrames']=1
 y=copy.deepcopy(x);y['playback']['playedFrames']=2
 with concurrent.futures.ThreadPoolExecutor(2) as pool:
  futures=[pool.submit(checkpoint,v,1) for v in (x,y)]
  deadline=time.monotonic()+2;contended=False
  while time.monotonic()<deadline:
   if int(sql("select count(*) from pg_stat_activity where wait_event='advisory'"))>=2:contended=True;break
   time.sleep(.02)
  results=[r.result() for r in futures]
 assert contended,'No actual simultaneous lock contention observed'
 assert sum(c==200 for c,_ in results)==1 and any(v.get('code')=='40001' for c,v in results if c!=200),results
 winner=x if results[0][0]==200 else y
 assert checkpoint(winner,1)[0]==200
 q='/rest/v1/session_conversations?record_key=eq.'+sid.lower()+'&select=payload,revision'
 code,rows=http(q);assert code==200 and len(rows)==1 and rows[0]['payload']==winner
 assert http(q,auth=False)[0] in (401,403)
 closed=copy.deepcopy(winner);closed['state']='ended';closed['revision']=3;closed['endedAt']=closed['startedAt']+60
 for turn in closed['turns']:turn['completion']='session_closed'
 assert checkpoint(closed,2)[0]==200
 assert checkpoint(closed,2)[0]==200
 assert checkpoint(winner,1)[1].get('code')=='40001'
 assert sql("select count(*) from public.transcript_fragments where conversation_key='"+sid+"'")=='0'
 assert sql("select count(*) from public.conversations where record_key='"+sid+"'")=='0'
 print('PASS: session Auth/REST exact readback, lost-ack replay, two observed contending clients with one stale rejection, closed replay, anonymous denial, no fragment or metadata rows')
finally:
 blocker.wait(timeout=10)
