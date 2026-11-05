#!/usr/bin/env python3
"""Explicit synthetic closed-session reconciliation in the already marked LOCAL stack.

No automatic/app recovery, production connection, source deletion, or service restart.
Run after run_native_local.py --serve-sdk. --apply-pending applies only additive
new reconciliation migrations whose predecessors exactly match the stack fingerprint.
All records, params and credentials exported under /tmp are mode0600.
"""
import argparse
import concurrent.futures
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from run_native_local import ROOT, literal, require


def private_json(path,value):
    fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
    with os.fdopen(fd,'w') as out:
        os.fchmod(out.fileno(),0o600);json.dump(value,out)


def export_exact_races(sql,env,psql,owner,output):
    """Read back one exact consistent server snapshot after each real two-connection race."""
    command=[str(psql),'--no-psqlrc','-qAt','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose']
    claims=literal(json.dumps({'sub':owner,'role':'authenticated'}))
    def transaction(statement):return "begin;set local role authenticated;select set_config('request.jwt.claims',"+claims+",true);"+statement+"commit;"
    def call(name,params):return 'select public.'+name+'('+','.join(literal(json.dumps(p))+'::jsonb' if isinstance(p,(list,dict)) else str(p) for p in params)+');'
    def overlap(first,second):
        suffix=uuid.uuid4().hex[:8];a_name='journal_exact_hold_'+suffix;b_name='journal_exact_wait_'+suffix
        a=subprocess.Popen(command,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=dict(env,PGAPPNAME=a_name))
        a.stdin.write(transaction(first+'select pg_sleep(1.5);'));a.stdin.close()
        deadline=time.monotonic()+5
        while time.monotonic()<deadline:
            if sql('select count(*) from pg_stat_activity where application_name='+literal(a_name)+" and state='active' and wait_event='PgSleep'")=='1':break
            time.sleep(0.02)
        else:raise AssertionError('First connection failed to reach its lock-holding barrier')
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            def second_client():return subprocess.run(command,input=transaction(second),capture_output=True,text=True,env=dict(env,PGAPPNAME=b_name),timeout=15)
            future=pool.submit(second_client);waited=False;deadline=time.monotonic()+1
            while time.monotonic()<deadline:
                if sql('select count(*) from pg_stat_activity where application_name='+literal(b_name)+" and wait_event_type='Lock'")=='1':waited=True;break
                time.sleep(0.02)
            assert waited,'No actual separate-connection lock wait observed'
            a.wait(timeout=10);assert a.returncode==0,'First race writer failed: '+a.stderr.read()[-700:]
            b=future.result(timeout=15);assert b.returncode==0,'Second race writer failed: '+b.stderr[-700:]
        return waited
    def make_session(sid,day,started,pieces,revision,closed):
        ordered=sorted(pieces,key=lambda p:(float(p.get('startMS',p['sequence'])),p['sequence']));groups=[]
        for p in ordered:
            if groups and groups[-1][-1]['speaker']==p['speaker']:groups[-1].append(p)
            else:groups.append([p])
        turns=[]
        for group in groups:
            turn=dict(id=sid+':'+group[0]['id'],sessionID=sid,speaker=group[0]['speaker'],receivedAt=group[0]['receivedAt'],
                text=''.join(p['text'] for p in group),sourceEventIDs=[p['id'] for p in group],interrupted=False,
                interruptionStatus='none_observed',completion='session_closed' if closed else 'provisional',
                boundary='speaker_change_inferred',heard='unverified',changedAtRevision=revision)
            starts=[p['startMS'] for p in group if 'startMS' in p];ends=[p['endMS'] for p in group if 'endMS' in p]
            if starts:turn['startMS']=min(starts)
            if ends:turn['endMS']=max(ends)
            if turns and 'startMS' in turn and 'endMS' in turns[-1] and turn['startMS']<turns[-1]['endMS']:turn['boundary']='overlap_inferred'
            turns.append(turn)
        raw={p['id']:json.dumps(p,sort_keys=True,separators=(',',':')) for p in pieces}
        capture=dict(schemaVersion=2,conversationID=sid,dayKey=day,timeZone='UTC',startedAt=started,state='ended' if closed else 'capturing',
            revision=revision,turns=turns,sourcePieces=raw,sourceHashes={k:hashlib.sha256(v.encode()).hexdigest() for k,v in raw.items()},
            playback=dict(playedFrames=0,queuedFrames=0,stopped=False,interrupted=False))
        if closed:capture['endedAt']=started+10
        return capture
    def read_records(day):
        where='c.user_id='+literal(owner)+'::uuid and c.day_key='+literal(day)+'::date'
        result=sql("select coalesce(jsonb_agg(jsonb_build_object('table',t,'record_key',record_key,'day_key',day_key,'conversation_key',conversation_key,'payload',payload,'expected_revision',revision) order by t,record_key),'[]') from ("
            "select 'conversations' as t,c.record_key,c.day_key,c.conversation_key,c.payload,c.revision from public.conversations c where "+where+
            " union all select 'transcript_fragments',f.record_key,f.day_key,f.conversation_key,f.payload,f.revision from public.transcript_fragments f join public.conversations c on c.user_id=f.user_id and c.record_key=f.conversation_key where "+where+
            " union all select 'daily_conversations',c.record_key,c.day_key,c.conversation_key,c.payload,c.revision from public.daily_conversations c where "+where+") exact_snapshot")
        return json.loads(result)
    cases=[]
    for order in ['legacy-first','checkpoint-first']:
        used=set(json.loads(sql("select coalesce(jsonb_agg(day_key::text),'[]') from public.daily_conversations where user_id="+literal(owner)+'::uuid')))
        day=next((dt.date(2000,4,1)+dt.timedelta(days=i)).isoformat() for i in range(1000) if (dt.date(2000,4,1)+dt.timedelta(days=i)).isoformat() not in used)
        base=(dt.datetime.combine(dt.date.fromisoformat(day),dt.time(12),dt.timezone.utc)-dt.datetime(2001,1,1,tzinfo=dt.timezone.utc)).total_seconds()
        started=base+100;sid=str(uuid.uuid4()).upper()
        pieces=[dict(id='a',speaker='user',text='Again. ',sequence=0,receivedAt=started+0.125,startMS=0,endMS=5),
                dict(id='c',speaker='user',text='Again. ',sequence=1,receivedAt=started+1.125,startMS=20,endMS=30),
                dict(id='b',speaker='assistant',text='Okay.',sequence=2,receivedAt=started+2.125,startMS=10,endMS=15)]
        def metadata(count,closed):
            parent=dict(id=sid,date=base,startedAt=started,state='captured' if closed else 'capturing',closeConfirmed=closed,
                applied=False,isJournalSession=True,nextSequence=count,durationSeconds=10 if closed else 0)
            if closed:parent['endedAt']=started+10
            return parent
        def legacy(count,closed,expected,include_fragments=True):
            batch=[dict(table='conversations',record_key=sid,day_key=day,expected_revision=expected,payload=metadata(count,closed))]
            if include_fragments:
                for p in pieces[:count]:
                    identity=sid+':'+p['id'];batch.append(dict(table='transcript_fragments',record_key=identity,conversation_key=sid,
                        expected_revision=0,payload=dict(p,id=identity,conversationID=sid)))
            return call('sync_journal_records',[batch])
        initial=make_session(sid,day,started,pieces[:1],1,False);complete=make_session(sid,day,started,pieces,1,False)
        sql(transaction(legacy(1,False,0)))
        if order=='legacy-first':observed=overlap(legacy(3,False,1),call('checkpoint_daily_conversation',[complete,0]));expected_race=complete
        else:observed=overlap(call('checkpoint_daily_conversation',[initial,0]),legacy(3,False,1));expected_race=initial
        race_records=read_records(day);race_daily=next(r['payload'] for r in race_records if r['table']=='daily_conversations')
        assert len(race_records)==5 and race_daily['sessions']==[expected_race],'Exact race output differs from expected serialization'
        # Complete the ordinary upload/End contract AFTER the race; never compose a pretend closed snapshot.
        sql(transaction(legacy(3,True,2,include_fragments=False)))
        final=make_session(sid,day,started,pieces,2,True)
        sql(transaction(call('checkpoint_daily_conversation',[final,1])))
        records=read_records(day);saved=next(r['payload'] for r in records if r['table']=='daily_conversations')
        assert len(records)==5 and saved['sessions']==[final]
        expected=[dict(p,id=sid+':'+p['id'],conversationID=sid) for p in pieces]
        actual=sorted((r['payload'] for r in records if r['table']=='transcript_fragments'),key=lambda p:p['sequence'])
        assert actual==expected and next(r['payload'] for r in records if r['table']=='conversations')==metadata(3,True)
        # Exact server receipt replay cannot change either the exported document or its revision.
        sql(transaction(call('checkpoint_daily_conversation',[final,1])))
        assert read_records(day)==records
        cases.append(dict(name=order,records=records,raceRecords=race_records,expectedConversation=metadata(3,True),
            expectedFragments=expected,observedLockWait=observed,finalCheckpointRevision=2))
        print('PASS: exact '+order+' separate-connection race, ordinary close/final drain, one-snapshot native export and replay')
    private_json(output,dict(cases=cases))
    print('READY: two exact real-race native restore fixtures exported privately; no composed daily payloads')


def main():
    if not __debug__:raise SystemExit('Run without Python optimization')
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--disposable',action='store_true')
    parser.add_argument('--status',type=Path,required=True)
    parser.add_argument('--sdk-fixture',type=Path,required=True)
    parser.add_argument('--psql',type=Path,required=True)
    parser.add_argument('--apply-pending',action='store_true')
    parser.add_argument('--refresh-reconciliation-draft',action='store_true',help='Explicitly refresh only the unshipped reconciliation draft in this synthetic stack')
    parser.add_argument('--export-race-fixtures',type=Path,help='Export exact finalized records from both genuinely concurrent legacy/checkpoint lock orders; SQL-only, no gateway required')
    args=parser.parse_args()
    require(args.disposable,'Explicit disposable authorization required')
    require(all(p.resolve().is_relative_to(Path('/tmp').resolve()) and p.stat().st_mode&0o777==0o600 for p in [args.status,args.sdk_fixture]),'Private /tmp status and SDK fixture required')
    status=json.loads(args.status.read_text());fixture=json.loads(args.sdk_fixture.read_text())
    project=Path(status['identity']['project_root']).resolve()
    require(status['runtime']=='native' and project.is_relative_to(Path('/tmp').resolve()) and (project/'.journal-disposable-test').is_file(),'Marked native disposable stack required')
    db=urllib.parse.urlsplit(status['env']['DB_URL']);api=fixture['baseURL'].rstrip('/')
    require(db.hostname in ['127.0.0.1','localhost','::1'] and urllib.parse.urlsplit(api).hostname in ['127.0.0.1','localhost','::1'],'Loopback only')
    env=dict(os.environ,PGHOST=db.hostname,PGPORT=str(db.port),PGUSER=db.username,PGPASSWORD=db.password,PGDATABASE=db.path.lstrip('/'),PGCONNECT_TIMEOUT='5')
    def sql(statement):
        r=subprocess.run([str(args.psql),'--no-psqlrc','-qAt','-v','ON_ERROR_STOP=1'],input=statement,text=True,capture_output=True,env=env,timeout=20)
        require(r.returncode==0,'Local synthetic SQL failed: '+r.stderr[-800:]);return r.stdout.strip()
    pattern=r'^journal-(owner|other)-[a-f0-9]{12}@example[.]invalid$'
    require(sql('select count(*) from auth.users where email is null or email !~ '+literal(pattern))=='0','Non-synthetic Auth users present')
    require(sql('select count(*) from journal_private.owner_emails where email !~ '+literal(pattern))=='0','Non-synthetic owner present')
    require(sql('select count(*) from auth.users u join journal_private.owner_emails e on e.email=u.email where u.id='+literal(fixture['ownerID'])+'::uuid')=='1','SDK fixture owner is not the verified synthetic owner')
    migrations={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((ROOT/'supabase/migrations').glob('*.sql'))}
    marker=project/'.journal-gate-migrations.json';previous=json.loads(marker.read_text())
    changed=[k for k,v in previous.items() if migrations.get(k)!=v]
    require(not changed or args.refresh_reconciliation_draft and all(k.endswith('_reconcile_daily_conversation_sources.sql') for k in changed),'Existing predecessor migration fingerprint changed')
    pending=sorted(set(migrations)-set(previous))
    if pending:
        require(args.apply_pending and all(p.endswith('_reconcile_daily_conversation_sources.sql') and p>max(previous) for p in pending),'Only explicitly authorized additive reconciliation migration allowed')
        for name in pending:sql('begin;'+(ROOT/'supabase/migrations'/name).read_text()+'commit;')
        private_json(marker,migrations);sql("notify pgrst,'reload schema'")
    for name in changed:sql('begin;'+(ROOT/'supabase/migrations'/name).read_text()+'commit;')
    if changed:private_json(marker,migrations);sql("notify pgrst,'reload schema'")
    print('PASS: isolated reconciliation migration applied/verified with exact predecessor fingerprint')
    if args.export_race_fixtures:
        require(args.export_race_fixtures.resolve().is_relative_to(Path('/tmp').resolve()),'Race fixture output must remain private under /tmp')
        export_exact_races(sql,env,args.psql,fixture['ownerID'],args.export_race_fixtures)
        fixture['raceFixturesPath']=str(args.export_race_fixtures);private_json(args.sdk_fixture,fixture)
        return

    def http(path,body=None):
        req=urllib.request.Request(api+path,data=json.dumps(body).encode() if body is not None else None,
            headers={'apikey':fixture['anonKey'],'Authorization':'Bearer '+fixture['accessToken'],'Content-Type':'application/json'})
        try:
            with urllib.request.urlopen(req,timeout=20) as response:return response.status,json.load(response)
        except urllib.error.HTTPError as error:
            return error.code,json.load(error)
    def rpc(name,params):return http('/rest/v1/rpc/'+name,params)
    # The reviewed synthetic candidate preserves prior proof STRINGS; only SQL-backed late evidence is added.
    shared=json.loads((ROOT/'MirrorJournalTests/Fixtures/DailyConversationSQLContract.json').read_text())
    template=next(c for c in shared['cases'] if c['name']=='late-opposite-speaker')
    metadata=json.loads(json.dumps(next(r['payload'] for r in template['records'] if r['table']=='conversations')))
    candidate=json.loads(json.dumps(next(r['payload']['sessions'][0] for r in template['records'] if r['table']=='daily_conversations')))
    code,days=http('/rest/v1/daily_conversations?select=day_key');assert code==200
    used={r['day_key'] for r in days}
    day=next((dt.date(2000,1,10)+dt.timedelta(days=i)).isoformat() for i in range(1,1000)
             if (dt.date(2000,1,10)+dt.timedelta(days=i)).isoformat() not in used)
    offset=(dt.date.fromisoformat(day)-dt.date.fromisoformat(candidate['dayKey'])).days*86400
    candidate['dayKey']=day
    for field in ['startedAt','endedAt','recoveryObservedAt']:
        if field in candidate:candidate[field]+=offset
    for field in ['date','startedAt','endedAt']:
        if field in metadata:metadata[field]+=offset
    for turn in candidate['turns']:turn['receivedAt']+=offset
    for event,raw in list(candidate['sourcePieces'].items()):
        piece=json.loads(raw);piece['receivedAt']+=offset
        candidate['sourcePieces'][event]=json.dumps(piece,sort_keys=True,separators=(',',':'))
    old_sid=candidate['conversationID'];sid=str(uuid.uuid4()).upper()
    candidate=json.loads(json.dumps(candidate).replace(old_sid,sid));metadata['id']=sid
    candidate['endedAt']=metadata['endedAt']
    for event,text in [('a','Again. '),('c','Again. '),('b','Okay.')]:
        piece=json.loads(candidate['sourcePieces'][event]);piece['text']=text
        raw=json.dumps(piece,sort_keys=True,separators=(',',':'))
        candidate['sourcePieces'][event]=raw;candidate['sourceHashes'][event]=hashlib.sha256(raw.encode()).hexdigest()
    for turn in candidate['turns']:turn['text']=''.join(json.loads(candidate['sourcePieces'][e])['text'] for e in turn['sourceEventIDs'])
    original=json.loads(json.dumps(candidate));original['revision']=1
    original['sourcePieces'].pop('b');original['sourceHashes'].pop('b')
    turn=json.loads(json.dumps(original['turns'][0]));turn.update(text='Again. Again. ',sourceEventIDs=['a','c'],startMS=0,endMS=30,changedAtRevision=1)
    original['turns']=[turn]
    candidate['turns'][0]['id']=sid+':regrouped-a'
    records=[dict(table='conversations',record_key=sid,day_key=day,expected_revision=0,payload=metadata)]
    for raw in candidate['sourcePieces'].values():
        piece=json.loads(raw);identity=sid+':'+piece['id']
        records.append(dict(table='transcript_fragments',record_key=identity,conversation_key=sid,expected_revision=0,payload=dict(piece,id=identity,conversationID=sid)))
    code,ack=rpc('checkpoint_daily_conversation',{'session_payload':original,'expected_revision':0})
    assert code==200 and ack=={'revision':1}
    code,_=rpc('sync_journal_records',{'records':records});assert code==200
    def read_records():
        result=[]
        for table,where in [('conversations','record_key=eq.'+sid),('transcript_fragments','conversation_key=eq.'+sid),('daily_conversations','day_key=eq.'+day)]:
            code,rows=http('/rest/v1/'+table+'?select=record_key,day_key,conversation_key,payload,revision&'+where)
            assert code==200
            result.extend(dict(table=table,record_key=r['record_key'],day_key=r['day_key'],conversation_key=r['conversation_key'],payload=r['payload'],expected_revision=r['revision']) for r in rows)
        return result
    before=read_records();before_daily=next(r['payload'] for r in before if r['table']=='daily_conversations')
    before_session=next(s for s in before_daily['sessions'] if s['conversationID']==sid)
    assert before_session==original and len(before)==5,'Closed v2-first gap not reproduced with complete native records'
    legacy_revision=next(r['expected_revision'] for r in before if r['table']=='conversations')
    params={'session_payload':candidate,'expected_revision':1,'expected_legacy_revision':legacy_revision}
    code,error=rpc('checkpoint_daily_conversation',{'session_payload':candidate,'expected_revision':1})
    assert code>=400 and error['code']=='23514','Normal checkpoint unexpectedly amended closed session'
    code,error=rpc('reconcile_daily_conversation_sources',dict(params,expected_legacy_revision=legacy_revision+1))
    assert code>=400 and error['code']=='40001','Stale legacy snapshot accepted'
    code,ack=rpc('reconcile_daily_conversation_sources',params);assert code==200 and ack=={'revision':2},'Explicit owner repair failed'
    after=read_records();daily_revision=next(r['expected_revision'] for r in after if r['table']=='daily_conversations')
    code,replay=rpc('reconcile_daily_conversation_sources',params);assert code==200 and replay==ack
    after_replay=read_records();assert next(r['expected_revision'] for r in after_replay if r['table']=='daily_conversations')==daily_revision
    code,error=rpc('checkpoint_daily_conversation',{'session_payload':original,'expected_revision':0})
    assert code>=400 and error['code']=='40001','Old closed outbox did not become an explicit review conflict'
    original_rows=lambda rows:sorted((r for r in rows if r['table']!='daily_conversations'),key=lambda r:(r['table'],r['record_key']))
    assert original_rows(before)==original_rows(after_replay),'Repair changed original metadata or fragments'
    restored_session=next(s for r in after_replay if r['table']=='daily_conversations' for s in r['payload']['sessions'] if s['conversationID']==sid)
    assert restored_session==candidate
    # Export only this exact daily document; all SDK-owner sessions on that day must be fully shaped.
    base=Path('/tmp/journal-native-sdk')
    before_path=str(base)+'-before-reconciliation-records.json';after_path=str(base)+'-catchup-records.json';params_path=str(base)+'-reconciliation-params.json'
    private_json(before_path,before);private_json(after_path,after_replay);private_json(params_path,params)
    fixture.update(reconciliationParamsPath=params_path,beforeReconciliationRecordsPath=before_path,
        restoreRecordsPath=after_path,reconciliationSessionID=sid,reconciliationDayKey=day,expectedFragmentCount=3)
    private_json(args.sdk_fixture,fixture)
    print('PASS: actual JWT closed-v2/late-legacy gap, strict CAS, explicit repair and exact replay')
    print('PASS: original full ConversationBackup/FragmentBackup records unchanged; repeated words retained by distinct event IDs')
    print('PASS: old closed outbox returns 40001 without replacing repaired server evidence')
    print('READY: private native before/after restore records and accepted reconciliation params exported')
    print('LIMIT: explicit engineering recovery only; closed phone outbox is not automatically rewritten')


if __name__=='__main__':main()
