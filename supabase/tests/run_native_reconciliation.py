#!/usr/bin/env python3
"""Explicit synthetic closed-session reconciliation in the already marked LOCAL stack.

No automatic/app recovery, production connection, source deletion, or service restart.
Run after run_native_local.py --serve-sdk. --apply-pending applies only additive
new reconciliation migrations whose predecessors exactly match the stack fingerprint.
All records, params and credentials exported under /tmp are mode0600.
"""
import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import subprocess
import urllib.error
import urllib.parse
import urllib.request
import uuid
from run_native_local import ROOT, literal, require


def private_json(path,value):
    fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
    with os.fdopen(fd,'w') as out:
        os.fchmod(out.fileno(),0o600);json.dump(value,out)


def main():
    if not __debug__:raise SystemExit('Run without Python optimization')
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--disposable',action='store_true')
    parser.add_argument('--status',type=Path,required=True)
    parser.add_argument('--sdk-fixture',type=Path,required=True)
    parser.add_argument('--psql',type=Path,required=True)
    parser.add_argument('--apply-pending',action='store_true')
    parser.add_argument('--refresh-reconciliation-draft',action='store_true',help='Explicitly refresh only the unshipped reconciliation draft in this synthetic stack')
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
