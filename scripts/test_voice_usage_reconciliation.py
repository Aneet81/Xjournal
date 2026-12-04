import argparse,ctypes as c,os,socket,subprocess,tempfile,time,re,json
from pathlib import Path
args=argparse.ArgumentParser(description='Fresh local PostgreSQL synthetic reconciliation gate; no production access/downloads')
args.add_argument('--disposable',action='store_true');args.add_argument('--binary-root',type=Path,required=True);args=args.parse_args()
if not args.disposable:raise SystemExit('Explicit disposable confirmation required')
ROOT=Path(__file__).resolve().parents[1];BIN=args.binary_root.resolve()/'bin'
for file in [BIN/'postgres',BIN/'initdb',BIN.parent/'lib/libpq.dylib']:
 if not file.is_file():raise SystemExit('Missing cached native PostgreSQL file')
pq=c.CDLL(str(BIN.parent/'lib/libpq.dylib'))
for name,args,rest in [('PQconnectdb',[c.c_char_p],c.c_void_p),('PQstatus',[c.c_void_p],c.c_int),('PQexec',[c.c_void_p,c.c_char_p],c.c_void_p),('PQresultStatus',[c.c_void_p],c.c_int),('PQresultErrorMessage',[c.c_void_p],c.c_char_p),('PQntuples',[c.c_void_p],c.c_int),('PQnfields',[c.c_void_p],c.c_int),('PQgetvalue',[c.c_void_p,c.c_int,c.c_int],c.c_char_p),('PQclear',[c.c_void_p],None),('PQfinish',[c.c_void_p],None)]:
 f=getattr(pq,name);f.argtypes=args;f.restype=rest
root=Path(tempfile.mkdtemp(prefix='voice-hold-local-',dir='/private/tmp'));root.chmod(0o700);(root/'.journal-disposable-test').write_text('Synthetic voice accounting only')
with socket.socket() as sock:sock.bind(('127.0.0.1',0));port=sock.getsockname()[1]
log=(root/'postgres.log').open('w');proc=None;conn=None
try:
 r=subprocess.run([str(BIN/'initdb'),'-D',str(root/'data'),'--auth=trust','--no-locale'],capture_output=True,text=True,timeout=30)
 (root/'initdb.log').write_text(r.stdout+r.stderr);assert r.returncode==0,'initdb failed'
 proc=subprocess.Popen([str(BIN/'postgres'),'-D',str(root/'data'),'-h','127.0.0.1','-p',str(port),'-k',str(root)],stdout=log,stderr=log)
 for _ in range(100):
  conn=pq.PQconnectdb(f'host=127.0.0.1 port={port} dbname=postgres connect_timeout=1'.encode())
  if pq.PQstatus(conn)==0:break
  pq.PQfinish(conn);conn=None;time.sleep(.1)
 assert conn,'local database unavailable'
 def sql(text,fail=False):
  result=pq.PQexec(conn,text.encode());status=pq.PQresultStatus(result)
  try:
   if fail:assert status==7,'expected SQL rejection';return
   assert status in (1,2),pq.PQresultErrorMessage(result).decode()
   return [[pq.PQgetvalue(result,i,j).decode() for j in range(pq.PQnfields(result))] for i in range(pq.PQntuples(result))]
  finally:pq.PQclear(result)
 def scalar(text):return sql(text)[0][0]
 def table(text,name):return re.search(r'create table '+re.escape(name)+r' \([\s\S]*?\n\);',text).group(0)
 def function(text,name):return re.search(r'create or replace function public\.'+name+r'\([\s\S]*?end(?:;)?\s*\$\$;',text,re.I).group(0)
 baseline=(ROOT/'supabase/migrations/20261124233416_talk_beta_admissions.sql').read_text()
 durable=(ROOT/'supabase/migrations/20261130015944_durable_journal_services.sql').read_text()
 shared=(ROOT/'supabase/migrations/20261130015955_shared_voice_allowances.sql').read_text()
 sql('create schema auth;create schema journal_private;create table auth.users(id uuid primary key);')
 sql(table(baseline,'journal_private.talk_voice_limits')+"insert into journal_private.talk_voice_limits values(true,18000,600);"+table(baseline,'journal_private.talk_voice_reservations'))
 sql(table(durable,'journal_private.service_instances')+table(durable,'journal_private.call_controls'))
 sql('alter table journal_private.call_controls add column voice_reservation uuid,add column voice_deadline timestamptz,add column voice_budget_hold boolean not null default false;')
 sql(function(shared,'reserve_talk_voice'));sql(function(shared,'record_journal_call_terminal'))
 ids={n:f'00000000-0000-4000-8000-{i:012d}' for i,n in enumerate(['owner','talk','reservation','controller','other','other_talk','other_reservation','new_talk'],1)}
 o,t,r,host,other,ot,orr,nt=[ids[n] for n in ids]
 sql(f"insert into auth.users values('{o}'),('{other}');insert into journal_private.service_instances values('{host}','supervisor','local-only',now());insert into journal_private.talk_voice_reservations(id,owner_id,talk_id,budget_day,reserved_seconds,used_seconds,deadline) values('{r}','{o}','{t}',current_date,600,null,now()),('{orr}','{other}','{ot}',current_date,600,120,now());insert into journal_private.call_controls(user_id,talk_id,session_id,consent_id,request_hash,controller,provider_id,state,seconds,final,client_lease,voice_reservation,voice_budget_hold) values('{o}','{t}','{o}','{o}',repeat('a',64),'{host}','synthetic_closed','closed',634,true,false,'{r}',true);")
 assert json.loads(scalar(f"select public.reserve_talk_voice('{other}','{nt}');"))['status']=='denied'
 sql(f"update journal_private.talk_voice_reservations set used_seconds=634 where id='{r}';",fail=True)
 print('PASS original constraint prevents honest overrun settlement')
 constraint_sql=(ROOT/'server/live-gateway/sql/voice-usage-overrun-constraint.candidate.sql').read_text()
 sql('alter table journal_private.talk_voice_reservations drop constraint talk_voice_reservations_check;alter table journal_private.talk_voice_reservations add constraint talk_voice_reservations_check check(used_seconds>=-1);')
 sql(constraint_sql,fail=True);sql('rollback;')
 assert '-1' in scalar("select pg_get_constraintdef(oid) from pg_constraint where conrelid='journal_private.talk_voice_reservations'::regclass and conname='talk_voice_reservations_check'")
 print('PASS unexpected constraint rejects schema candidate without changing it')
 sql('alter table journal_private.talk_voice_reservations drop constraint talk_voice_reservations_check;')
 sql(constraint_sql,fail=True);sql('rollback;')
 assert scalar("select count(*) from pg_constraint where conrelid='journal_private.talk_voice_reservations'::regclass and conname='talk_voice_reservations_check'")=='0'
 print('PASS absent constraint rejects schema candidate without creating it')
 sql('alter table journal_private.talk_voice_reservations add constraint talk_voice_reservations_check check(used_seconds between 0 and reserved_seconds);')
 sql(constraint_sql)
 before=scalar("select json_agg(t order by id)::text from journal_private.talk_voice_reservations t")
 reconcile=(ROOT/'server/live-gateway/sql/voice-usage-reconcile.candidate.sql').read_text()
 expected_deadline=scalar(f"select deadline from journal_private.talk_voice_reservations where id='{r}'")
 sql(f"update journal_private.call_controls set voice_deadline='{expected_deadline}'::timestamptz where talk_id='{t}'")
 def start(reservation=r):sql(f"begin;set local journal_reconcile.owner='{o}';set local journal_reconcile.talk='{t}';set local journal_reconcile.reservation='{reservation}';set local journal_reconcile.provider='synthetic_closed';set local journal_reconcile.deadline='{expected_deadline}';set local journal_reconcile.budget_day='{scalar('select current_date')}';")
 start(orr);sql(reconcile,fail=True);sql('rollback;')
 assert scalar("select json_agg(t order by id)::text from journal_private.talk_voice_reservations t")==before
 print('PASS mismatched owner/reservation rejects atomically')
 start();sql(f"update journal_private.call_controls set seconds=635 where talk_id='{t}'");sql(reconcile,fail=True);sql('rollback;')
 assert scalar(f"select seconds from journal_private.call_controls where talk_id='{t}'")=='634'
 print('PASS changed terminal snapshot rejects atomically')
 snapshot=scalar(f"select (to_jsonb(c)-'voice_budget_hold')::text from journal_private.call_controls c where talk_id='{t}'")
 start();sql(reconcile);sql('commit;')
 assert scalar(f"select used_seconds from journal_private.talk_voice_reservations where id='{r}'")=='634'
 assert scalar(f"select reserved_seconds from journal_private.talk_voice_reservations where id='{r}'")=='600'
 assert scalar(f"select used_seconds from journal_private.talk_voice_reservations where id='{orr}'")=='120'
 assert scalar(f"select (to_jsonb(c)-'voice_budget_hold')::text from journal_private.call_controls c where talk_id='{t}'")==snapshot
 assert scalar(f"select voice_budget_hold from journal_private.call_controls where talk_id='{t}'")=='f'
 print('PASS exact settlement preserves real634/planned600/provider/deadline and other user')
 assert json.loads(scalar(f"select public.reserve_talk_voice('{o}','{nt}');"))['status']=='denied'
 sql('begin;update journal_private.talk_voice_limits set global_seconds=1000;')
 shared_remaining=json.loads(scalar(f"select public.reserve_talk_voice('{other}','{nt}');"))
 assert shared_remaining['status']=='reserved' and shared_remaining['seconds']==246
 sql('rollback;')
 print('PASS shared remaining budget deducts full634, not reserved600')
 sql(f"begin;insert into journal_private.call_controls(user_id,talk_id,session_id,consent_id,request_hash,controller,provider_id,state,seconds,final,client_lease,voice_budget_hold) values('{other}','{ot}','{other}','{other}',repeat('b',64),'{host}','synthetic_other_hold','closed',3,true,false,true);")
 assert json.loads(scalar(f"select public.reserve_talk_voice('{other}','{nt}');"))['status']=='denied'
 sql('rollback;')
 print('PASS unrelated hold still blocks reservations')
 sql(f"update journal_private.talk_voice_reservations set used_seconds=-1 where id='{r}';",fail=True)
 print('PASS negative usage remains prohibited')
 x=json.loads(scalar(f"select public.reserve_talk_voice('{other}','{nt}');"));assert x['status']=='reserved' and x['seconds']==480
 print('PASS exhausted owner stays denied; other owner retains only own remaining480')
 start();sql(reconcile,fail=True);sql('rollback;')
 assert scalar(f"select used_seconds from journal_private.talk_voice_reservations where id='{r}'")=='634'
 print('PASS reconciliation replay cannot double-count')
 assert scalar(f"select public.record_journal_call_terminal('{o}','{t}','synthetic_closed',634)")=='t'
 assert scalar(f"select voice_budget_hold from journal_private.call_controls where talk_id='{t}'")=='t'
 assert scalar(f"select used_seconds is null from journal_private.talk_voice_reservations where id='{r}'")=='t'
 print('PASS repeated overgrant terminal safely reasserts hold under unchanged service policy')
 sql(f"update journal_private.call_controls set voice_budget_hold=false where talk_id='{t}';update journal_private.talk_voice_reservations set used_seconds=634 where id='{r}';")
 sql('alter table journal_private.talk_voice_reservations drop constraint talk_voice_reservations_check;alter table journal_private.talk_voice_reservations add constraint talk_voice_reservations_check check(used_seconds between 0 and reserved_seconds);',fail=True)
 print('PASS old constraint cannot be blindly restored over honest overrun data')
 # Free watchdog eligibility probe using the actual migration function and synthetic rows.
 fn=re.search(r'create function public\.claim_orphan_journal_call\([\s\S]*?end \$\$;',durable).group(0)
 sql(fn)
 wd='00000000-0000-4000-8000-000000000099'
 sql(f"insert into journal_private.service_instances values('{wd}','watchdog','independent-local',now());update journal_private.call_controls set state='open',heartbeat=now(),voice_deadline=now()-interval '1 second' where talk_id='{t}';")
 assert scalar(f"select public.claim_orphan_journal_call('{wd}') is null")=='t'
 print('PASS expired deadline alone does not permit watchdog takeover of fresh call')
 sql(f"update journal_private.call_controls set heartbeat=now()-interval '44 seconds' where talk_id='{t}';")
 assert scalar(f"select public.claim_orphan_journal_call('{wd}') is null")=='t'
 print('PASS watchdog leaves call before45-second staleness threshold')
 sql(f"update journal_private.call_controls set heartbeat=now()-interval '46 seconds' where talk_id='{t}';")
 adopted=json.loads(scalar(f"select public.claim_orphan_journal_call('{wd}')"))
 assert adopted['provider_id']=='synthetic_closed' and adopted['state']=='closing' and adopted['controller']==wd
 assert scalar(f"select seconds from journal_private.call_controls where talk_id='{t}'")=='634'
 print('PASS watchdog adopts exact stale provider, preserves usage and does not create session')
 sql(f"update journal_private.service_instances set heartbeat=now()-interval '31 seconds' where id='{wd}';update journal_private.call_controls set heartbeat=now()-interval '46 seconds' where talk_id='{t}';")
 assert scalar(f"select public.claim_orphan_journal_call('{wd}') is null")=='t'
 print('PASS stale watchdog itself cannot claim')

 sql('create schema journal_internal;create function journal_internal.shared_text_authorized(uuid,uuid,uuid) returns boolean language sql as $$select true$$;')
 sql(function(shared,'update_journal_call'))
 sql(f"update journal_private.service_instances set heartbeat=now() where id='{wd}';update journal_private.call_controls set state='closing',heartbeat=now()-interval '46 seconds' where talk_id='{t}';")
 assert scalar(f"select public.update_journal_call('{o}','{t}',(select claim from journal_private.call_controls where talk_id='{t}'),'usage',null,635)")=='t'
 assert scalar(f"select public.claim_orphan_journal_call('{wd}') is null")=='t'
 assert scalar(f"select heartbeat>now()-interval '1 second' and voice_deadline<now() from journal_private.call_controls where talk_id='{t}'")=='t'
 print('PASS characterization: usage refresh makes expired closing call ineligible for watchdog')

 wd2='00000000-0000-4000-8000-000000000098'
 sql(f"insert into journal_private.service_instances values('{wd2}','watchdog','independent-local',now());update journal_private.call_controls set controller='{wd}',heartbeat=now()-interval '46 seconds',state='closing' where talk_id='{t}';")
 assert scalar(f"select public.claim_orphan_journal_call('{wd2}') is null")=='t'
 print('PASS characterization: restarted same-host watchdog cannot reclaim predecessor call')

 # Apply the replacement only to this disposable database, never a hosted project.
 before_policy=scalar("select row_to_json(limits)::text from journal_private.talk_voice_limits limits")
 before_usage=scalar("select jsonb_agg(to_jsonb(r) order by id)::text from journal_private.talk_voice_reservations r")
 sql((ROOT/'server/live-gateway/sql/voice-shutdown-recovery.candidate.sql').read_text())
 assert scalar("select row_to_json(limits)::text from journal_private.talk_voice_limits limits")==before_policy
 assert scalar("select jsonb_agg(to_jsonb(r) order by id)::text from journal_private.talk_voice_reservations r")==before_usage
 print('PASS recovery candidate changes no limit or reservation/usage row')
 def call_state(controller,age=0,expired=False):
  sql(f"update journal_private.call_controls set controller='{controller}',heartbeat=now()-make_interval(secs=>{age}),voice_deadline=now()+make_interval(secs=>{-1 if expired else 600}),state='open' where talk_id='{t}';")
 sql(f"update journal_private.service_instances set heartbeat=now() where id in ('{wd}','{wd2}','{host}');")
 call_state(host,44)
 assert scalar(f"select public.claim_orphan_journal_call('{wd}') is null")=='t'
 print('PASS recovery candidate preserves predeadline45-second staleness threshold')
 call_state(host,46)
 assert json.loads(scalar(f"select public.claim_orphan_journal_call('{wd}')"))['provider_id']=='synthetic_closed'
 print('PASS recovery candidate retains cross-domain stale-primary takeover')
 call_state(host,0,True)
 # Provider usage still refreshes heartbeat; deadline now wins independently.
 assert scalar(f"select public.update_journal_call('{o}','{t}',(select claim from journal_private.call_controls where talk_id='{t}'),'usage',null,636)")=='t'
 assert json.loads(scalar(f"select public.claim_orphan_journal_call('{wd}')"))['controller']==wd
 print('PASS expired primary is claimable despite a fresh usage heartbeat')
 same='00000000-0000-4000-8000-000000000097'
 sql(f"insert into journal_private.service_instances values('{same}','watchdog','local-only',now());")
 call_state(host,46,True)
 assert scalar(f"select public.claim_orphan_journal_call('{same}') is null")=='t'
 print('PASS same-domain watchdog cannot claim primary, including expired primary')
 call_state(wd,46,True)
 assert scalar(f"select public.claim_orphan_journal_call('{wd2}') is null")=='t'
 print('PASS restarted watchdog cannot steal fresh predecessor service ownership')
 sql(f"update journal_private.service_instances set heartbeat=now()-interval '31 seconds' where id='{wd}';")
 assert json.loads(scalar(f"select public.claim_orphan_journal_call('{wd2}')"))['controller']==wd2
 print('PASS restarted same-domain watchdog recovers stale predecessor call')
 call_state(wd2,0,True)
 assert scalar(f"select public.claim_orphan_journal_call('{same}') is null")=='t'
 print('PASS expired watchdog-owned call is not repeatedly stolen while its heartbeat is fresh')
 sql(f"update journal_private.service_instances set host_group='third-local' where id='{same}';")
 old_claim=scalar(f"select claim from journal_private.call_controls where talk_id='{t}'")
 call_state(host,0,True)
 sql('begin;')
 adopted=json.loads(scalar(f"select public.claim_orphan_journal_call('{wd2}')"))
 other_conn=pq.PQconnectdb(f'host=127.0.0.1 port={port} dbname=postgres connect_timeout=1'.encode())
 original_conn=conn
 try:
  assert pq.PQstatus(other_conn)==0
  conn=other_conn
  assert scalar(f"select count(*) from journal_private.call_controls where controller='{host}' and voice_deadline<now() and state='open'")=='1'
  assert scalar(f"select public.claim_orphan_journal_call('{same}') is null")=='t'
 finally:
  conn=original_conn;pq.PQfinish(other_conn)
 sql('commit;')
 assert adopted['claim']!=old_claim
 assert scalar(f"select public.update_journal_call('{o}','{t}','{old_claim}','unknown')")=='f'
 print('PASS atomic locked claim skips competing connection and fences old owner updates')
 sql((ROOT/'server/live-gateway/sql/voice-shutdown-recovery.rollback.sql').read_text())
 call_state(host,0,True)
 assert scalar(f"select public.claim_orphan_journal_call('{wd2}') is null")=='t'
 assert scalar("select row_to_json(limits)::text from journal_private.talk_voice_limits limits")==before_policy
 print('PASS function-only rollback restores old eligibility without limit or usage changes')
 (root/'report.json').write_text(json.dumps({'cases':29,'passed':True,'host':'127.0.0.1','newCluster':True,'productionAccess':False}))
 print('Evidence:',root)
finally:
 if conn:pq.PQfinish(conn)
 if proc:proc.terminate();proc.wait(timeout=10)
 log.close()
