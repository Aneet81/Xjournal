import test from 'node:test'
import assert from 'node:assert/strict'
import {spawn,spawnSync} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {once} from 'node:events'
import {WebSocket,WebSocketServer} from 'ws'
import {createGetDayResponsesBackend,createGetDayTool,DAY_FIELDS} from './get-day.mjs'
import {attachSideband} from './service-sideband.mjs'

const enabled=process.env.JOURNAL_GET_DAY_SQL==='1'
const A={owner:'a1111111-1111-4111-8111-111111111111',talkID:'a2222222-2222-4222-8222-222222222222',
  sessionID:'a3333333-3333-4333-8333-333333333333',consentID:'a4444444-4444-4444-8444-444444444444',providerID:'live_get_day_A'}
const B={owner:'b1111111-1111-4111-8111-111111111111',talkID:'b2222222-2222-4222-8222-222222222222',
  sessionID:'b3333333-3333-4333-8333-333333333333',consentID:'b4444444-4444-4444-8444-444444444444',providerID:'live_get_day_B'}
const primary='c1111111-1111-4111-8111-111111111111',watchdog='c2222222-2222-4222-8222-222222222222'
const literal=value=>value===null?'null':"'"+String(value).replaceAll("'","''")+"'"
function sql(query) {
  const r=spawnSync(process.env.PSQL_BINARY,['-XqAt','-v','ON_ERROR_STOP=1'],{input:query,encoding:'utf8'})
  assert.equal(r.status,0,'Synthetic database query failed: '+r.stderr)
  return r.stdout.trim()
}
function statement(name,params) {
  assert.match(name,/^[a-z_]+$/)
  const args=Object.entries(params).map(([key,value])=>{assert.match(key,/^p_[a-z_]+$/);return key+'=>'+literal(value)}).join(',')
  return 'set role service_role;select coalesce(to_jsonb(public.'+name+'('+args+'))::text,\'null\');'
}
// Real libpq/psql read, not a database mock. Abort closes the owned local query process.
async function rpc(name,params,signal) {
  signal?.throwIfAborted()
  return new Promise((resolve,reject)=>{
    const child=spawn(process.env.PSQL_BINARY,['-XqAt','-v','ON_ERROR_STOP=1'],{signal,env:{...process.env,PGAPPNAME:'get_day_fixture'}})
    let output='';child.stdout.on('data',b=>output+=b);child.stderr.resume()
    child.on('error',reject)
    child.on('exit',code=>{if(code!==0)reject(Error('Local RPC failed'));else {try{resolve(JSON.parse(output.trim()))}catch{reject(Error('Invalid local RPC result'))}}})
    child.stdin.on('error',()=>{});child.stdin.end(statement(name,params))
  })
}
const params=(b,date='2000-02-29')=>({p_owner:b.owner,p_talk:b.talkID,p_claim:b.claim,p_session:b.sessionID,p_consent:b.consentID,p_provider:b.providerID,p_date:date})
const read=(b,date='2000-02-29',signal=new AbortController().signal)=>createGetDayTool({rpc}).execute({date},{binding:b,signal})
const wait=async predicate=>{for(let i=0;i<100;i++){if(await predicate())return;await new Promise(r=>setTimeout(r,10))}assert.fail('Local condition did not settle')}
async function blockedJournal() {
  const child=spawn(process.env.PSQL_BINARY,['-XqAt','-v','ON_ERROR_STOP=1'],{env:{...process.env,PGAPPNAME:'get_day_blocker'}})
  child.stdout.resume();child.stderr.resume();const exited=once(child,'exit')
  child.stdin.end('begin;lock public.journal_entries in access exclusive mode;select pg_sleep(20);rollback;')
  await wait(()=>sql("select count(*) from pg_locks l join pg_stat_activity a using(pid) where a.application_name='get_day_blocker' and l.relation='public.journal_entries'::regclass and l.mode='AccessExclusiveLock' and l.granted")==='1')
  return async()=>{sql("select pg_terminate_backend(pid) from pg_stat_activity where application_name='get_day_blocker'");await exited}
}
const waitingRead=()=>sql("select count(*) from pg_stat_activity where application_name='get_day_fixture' and wait_event_type='Lock'")==='1'
async function sideband() {
  const server=new WebSocketServer({port:0,host:'127.0.0.1'});await once(server,'listening')
  const connected=once(server,'connection'),messages=[]
  const options=createGetDayResponsesBackend({rpc}).attachOptions(A,async()=>{
    const r=await rpc('journal_call_state',{p_owner:A.owner,p_talk:A.talkID,p_claim:A.claim})
    return r?.valid===true&&r.state==='open'
  })
  const channel=await attachSideband(A.providerID,'synthetic',{...options,dial:()=>new WebSocket('ws://127.0.0.1:'+server.address().port)})
  const [peer]=await connected;let closed=false
  peer.on('message',b=>messages.push(JSON.parse(b.toString())));peer.on('close',()=>closed=true)
  return {channel,peer,messages,get closed(){return closed},async dispose(){channel.dispose();await new Promise(r=>server.close(r))}}
}
const requestEvents=[{type:'session.delegation.created',delegation:{target:'responses',id:'delegation_db',response_id:'response_db'}},
  {type:'response.event',delegation_id:'delegation_db',event:{type:'response.created',response:{id:'response_db'}}},
  {type:'response.event',delegation_id:'delegation_db',event:{type:'response.output_item.done',item:{type:'function_call',name:'get_day',call_id:'call_db',arguments:'{"date":"2000-02-29"}'}}},
  {type:'response.event',delegation_id:'delegation_db',event:{type:'response.completed',response:{id:'response_db',output:[]}}}]
const sendRequest=peer=>{for(const e of requestEvents)peer.send(JSON.stringify(e))}
function refresh() {
  sql(`update auth.sessions set not_after=null;
    select public.touch_journal_service('${primary}','supervisor','fixture-primary');select public.touch_journal_service('${watchdog}','watchdog','fixture-watchdog');
    update public.hwmt_backend_settings set ai_consent_version=1,ai_consent_id=case user_id when '${A.owner}' then '${A.consentID}'::uuid else '${B.consentID}'::uuid end,ai_consent_at=now();
    update journal_private.call_controls set state='open',client_until=now()+interval '45 seconds',voice_deadline=now()+interval '10 minutes';`)
}
function seed() {
  assert.equal(process.env.PGHOST,'127.0.0.1')
  assert.match(process.env.JOURNAL_DISPOSABLE_DIR,/^\/private\/tmp\/xjournal-get-day-sql-/)
  assert.match(readFileSync(process.env.JOURNAL_DISPOSABLE_DIR+'/.journal-disposable-test','utf8'),/Synthetic get_day/)
  for(const b of [A,B]) {
    sql(`insert into auth.users values('${b.owner}','${b===A?'a':'b'}@example.invalid',now());
      insert into auth.sessions values('${b.sessionID}','${b.owner}',null);
      insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
      values('${b.owner}',true,1439,'UTC',1200,'2000-01-01',1,now(),'${b.consentID}');`)
  }
  sql(`update journal_private.service_control set allow_new=true;
    select public.touch_journal_service('${primary}','supervisor','fixture-primary');select public.touch_journal_service('${watchdog}','watchdog','fixture-watchdog');`)
  for(const b of [A,B]) {
    const c=JSON.parse(sql(`set role service_role;select public.begin_journal_call('${b.owner}','${b.talkID}','${b.sessionID}','${b.consentID}','${primary}',repeat('a',64),true);`))
    b.claim=c.claim
    sql(`set role service_role;select public.update_journal_call('${b.owner}','${b.talkID}','${b.claim}','provider','${b.providerID}');
      select public.update_journal_call('${b.owner}','${b.talkID}','${b.claim}','open');`)
  }
  const fields=Object.fromEntries(DAY_FIELDS.filter(k=>k!=='dayKey').map(k=>[k,k.startsWith('rating')?null:'']))
  for(const [b,date,patch] of [[A,'2000-02-29',{journal:'A exact saved words',wakeUp:'06:30',bedtime:'1-2',studyHours:'0',workHours:'2.5',learned:'A learning',forTomorrow:'A plan',didRight:'A right',didWrong:'A wrong',rating:2,ratingNumber:3.75,typedSources:[{id:'d1111111-1111-4111-8111-111111111111',createdAt:123,text:'EXCLUDED_PRIVATE_SOURCE'+'x'.repeat(30000)}]}],
    [B,'2000-02-29',{journal:'B_PRIVATE_JOURNAL'}],[B,'2000-03-02',{journal:'B_ONLY_DATE'}],
    [A,'2000-03-01',{}],[A,'2000-03-03',{journal:'語'.repeat(9000)}],[A,'2000-03-04',{journal:42}]]) {
    const payload={...fields,dayKey:date,...patch,archiveImportVersion:4,wakeEditedAt:123}
    sql(`insert into public.journal_entries(user_id,record_key,day_key,payload) values('${b.owner}','${date}','${date}',${literal(JSON.stringify(payload))}::jsonb);`)
  }
  sql(`insert into public.journal_entries(user_id,record_key,day_key,payload) values('${A.owner}','2000-03-05','2000-03-05','{"journal":"Partial saved row"}');`)
  // Demonstrate that the narrow reader works even without a broad server-role journal grant.
  sql('revoke select on public.journal_entries from service_role')
}

test('get_day through actual local PostgreSQL and the existing sideband',{skip:!enabled,timeout:60000},async t=>{
  seed()
  const original=sql('select md5(jsonb_agg(to_jsonb(j) order by user_id,record_key)::text) from public.journal_entries j')
  await t.test('same date is isolated by authenticated call; exact fields and old formats survive',async()=>{
    const a=await read(A),b=await read(B)
    assert.equal(a.status,'found');assert.equal(a.fields.journal,'A exact saved words');assert.equal(b.fields.journal,'B_PRIVATE_JOURNAL')
    assert.deepEqual(Object.keys(a.fields).sort(),[...DAY_FIELDS].sort());assert.equal(a.fields.bedtime,'1-2')
    assert.equal(a.fields.studyHours,'0');assert.equal(a.fields.rating,2);assert.equal(a.fields.ratingNumber,3.75)
    assert.ok(!JSON.stringify(a).includes('EXCLUDED_PRIVATE_SOURCE'));assert.ok(!JSON.stringify(a).includes('B_PRIVATE'))
    for(const patch of [{owner:B.owner},{sessionID:B.sessionID},{consentID:B.consentID},{providerID:B.providerID},{claim:B.claim}])assert.equal((await read({...A,...patch})).status,'access_denied')
  })
  await t.test('missing, blank, partial, malformed and oversized records are different',async()=>{
    const missing=await read(A,'2000-03-02'),blank=await read(A,'2000-03-01'),partial=await read(A,'2000-03-05')
    assert.equal(missing.status,'not_found');assert.equal(missing.fields,undefined)
    assert.equal(blank.status,'found');assert.equal(blank.fields.journal,'');assert.ok(blank.blankFields.includes('journal'))
    assert.equal(partial.status,'found');assert.equal(partial.fields.wakeUp,null);assert.ok(partial.missingFields.includes('wakeUp'))
    assert.equal((await read(A,'2000-03-03')).status,'too_large');assert.equal((await read(A,'2000-03-04')).status,'unavailable')
    assert.equal(await rpc('read_live_journal_day',params(A,'2000-02-30')).then(r=>r.status),'invalid_arguments')
  })
  await t.test('anon/authenticated cannot execute the reader; no broad journal grant is required',async()=>{
    for(const role of ['anon','authenticated']) {
      assert.equal(sql(`select has_function_privilege('${role}','public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text)','EXECUTE')`),'f')
      assert.equal(sql(`select has_function_privilege('${role}','journal_private.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text)','EXECUTE')`),'f')
    }
    assert.equal(sql("select has_table_privilege('service_role','public.journal_entries','SELECT')"),'f')
    assert.equal(sql("select prosecdef from pg_proc where oid='public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text)'::regprocedure"),'f')
  })
  await t.test('revoked consent, expired/removed login, closed call, stale watchdog and changed claim deny',async()=>{
    for(const mutation of [
      `update public.hwmt_backend_settings set ai_consent_id=gen_random_uuid() where user_id='${A.owner}'`,
      `update auth.sessions set not_after=now()-interval '1 second' where id='${A.sessionID}'`,
      `update journal_private.call_controls set state='closing' where user_id='${A.owner}'`,
      `update journal_private.service_instances set heartbeat=now()-interval '31 seconds' where kind='watchdog'`,
    ]) {refresh();sql(mutation);assert.equal((await read(A)).status,'access_denied')}
    refresh();sql(`delete from auth.sessions where id='${A.sessionID}'`);assert.equal((await read(A)).status,'access_denied')
    sql(`insert into auth.sessions values('${A.sessionID}','${A.owner}',null)`);refresh()
  })
  await t.test('real database result travels over a loopback sideband with replay protection',async()=>{
    refresh();const f=await sideband()
    try {
      f.channel.activateResponses();sendRequest(f.peer);await wait(()=>f.messages.length===2)
      assert.equal(JSON.parse(f.messages[0].item.output).fields.journal,'A exact saved words');assert.equal(f.messages[1].type,'response.create')
      sendRequest(f.peer);await new Promise(r=>setTimeout(r,50));assert.equal(f.messages.length,2)
    }finally{await f.dispose()}
  })
  await t.test('revocation or call closure during an actual sideband read suppresses results; close is not blocked',async()=>{
    for(const revoke of ['consent','close']) {
      refresh();const f=await sideband();let release=await blockedJournal()
      try {
        f.channel.activateResponses();sendRequest(f.peer);await wait(waitingRead)
        if(revoke==='consent')sql(`update public.hwmt_backend_settings set ai_consent_id=gen_random_uuid() where user_id='${A.owner}'`)
        else {
          // A delayed journal SELECT must not hold a call-row lock needed for protection.
          assert.equal(sql(`set lock_timeout='500ms';set role service_role;select public.update_journal_call('${A.owner}','${A.talkID}','${A.claim}','closing')`),'t')
        }
        await release();release=null
        await wait(()=>f.closed);assert.deepEqual(f.messages,[],'Stale day/result continuation escaped')
      }finally{if(release)await release();await f.dispose()}
    }
  })
  await t.test('End during a blocked real sideband read aborts and suppresses tool output',async()=>{
    refresh();const f=await sideband();let release=await blockedJournal()
    try {
      f.channel.activateResponses();sendRequest(f.peer);await wait(waitingRead)
      f.channel.stopResponses();await f.channel.closeSession()
      await release();release=null
      await wait(()=>sql("select count(*) from pg_stat_activity where application_name='get_day_fixture'")==='0')
      assert.ok(f.messages.every(e=>e.type==='session.close'))
    }finally{if(release)await release();await f.dispose()}
  })
  await t.test('cancellation aborts an actual blocked database read and never returns day contents',async()=>{
    refresh()
    const release=await blockedJournal()
    try {
      const controller=new AbortController(),pending=read(A,'2000-02-29',controller.signal)
      await wait(waitingRead)
      controller.abort();const result=await pending
      assert.equal(result.status,'cancelled');assert.equal(result.fields,undefined)
    }finally{await release();sql("select pg_terminate_backend(pid) from pg_stat_activity where application_name='get_day_fixture'")}
  })
  await t.test('failed real SQL execution reports unavailable, not missing',async()=>{
    refresh()
    sql('alter function public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) rename to held_read_live_journal_day')
    try{assert.equal((await read(A)).status,'unavailable')}
    finally{sql('alter function public.held_read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) rename to read_live_journal_day')}
  })
  assert.equal(sql('select md5(jsonb_agg(to_jsonb(j) order by user_id,record_key)::text) from public.journal_entries j'),original,'Reader changed saved journals')
})
