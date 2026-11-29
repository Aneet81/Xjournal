import test from 'node:test'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {createHandler as workHandler} from '../../supabase/functions/journal-work/handler.mjs'
import {createHandler as legacyHandler} from '../../supabase/functions/journal-ai/handler.mjs'
import {runWork} from './work-runner.mjs'
import {createCallSupervisor} from './call-supervisor.mjs'

const enabled=process.env.JOURNAL_DISPOSABLE_SQL==='1'
const owner='a1010101-0101-4101-8101-010101010101',sessionID='a2020202-0202-4202-8202-020202020202',consentID='a3030303-0303-4303-8303-030303030303'
const primary='a4040404-0404-4404-8404-040404040404',watchdog='a5050505-0505-4505-8505-050505050505',talk='a6060606-0606-4606-8606-060606060606'
function sql(text){const r=spawnSync(process.env.PSQL_BINARY,['-XqAt','-v','ON_ERROR_STOP=1','-c',text],{encoding:'utf8'});assert.equal(r.status,0,'Disposable SQL operation failed: '+r.stderr);return r.stdout.trim()}
function literal(value){if(value===null)return 'null';if(typeof value==='boolean'||typeof value==='number')return String(value);return "'"+(typeof value==='object'?JSON.stringify(value):value).replaceAll("'","''")+"'"+(typeof value==='object'?'::jsonb':'')}
async function rpc(name,params){assert.match(name,/^[a-z_]+$/);const argumentsSQL=Object.entries(params).map(([key,value])=>{assert.match(key,/^p_[a-z_]+$/);return key+'=>'+literal(value)}).join(',');return JSON.parse(sql('set role service_role;select coalesce(to_jsonb(public.'+name+'('+argumentsSQL+'))::text,\'null\');')||'null')}
const body={model:'gpt-6-luna',store:false,instructions:'Synthetic integration',input:'Only synthetic original words',text:{format:{type:'json_schema',strict:true,name:'full_session_journal',schema:{type:'object'}}}}
const authFetch=async url=>{
 const path=new URL(url).pathname
 if(path.endsWith('/user'))return Response.json({id:owner,email_confirmed_at:'yes'})
 if(path.endsWith('/is_journal_owner'))return Response.json(true)
 if(path.endsWith('/journal_gateway_access'))return Response.json({owner,sessionID,expiresAt:Date.now()+600000})
 if(path.endsWith('/hwmt_backend_settings'))return Response.json([{ai_consent_version:1,ai_consent_id:consentID}])
 assert.fail('Unexpected external network in integration test')
}
const request=payload=>new Request('https://fixture.supabase.co/functions/v1/journal-work',{method:'POST',headers:{Authorization:'Bearer synthetic.session.jwt','Content-Type':'application/json'},body:JSON.stringify(payload)})
function peer(id){const events=[];let wake,end=false;return {
 events:{async *[Symbol.asyncIterator](){while(true){if(events.length){yield events.shift();continue}if(end)return;await new Promise(r=>wake=r)}}},
 async closeSession(){events.push({type:'session.closed',sessionID:id,seconds:8});wake?.();wake=null},
 dispose(){end=true;wake?.();wake=null},
}}
test('real SQL + short Edge + long worker + legacy retry + independent watchdog',{skip:!enabled,timeout:240000},async()=>{
 assert.equal(process.env.PGHOST,'127.0.0.1');assert.match(readFileSync(process.env.JOURNAL_DISPOSABLE_DIR+'/.journal-disposable-test','utf8'),/synthetic tests only/i)
 sql("insert into auth.users values('"+owner+"','durable-integration@example.invalid',now());insert into auth.sessions values('"+sessionID+"','"+owner+"',null);insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id) values('"+owner+"',true,1439,'UTC',1200,'2026-11-28',1,now(),'"+consentID+"');update journal_private.service_control set allow_new=true;")
 const handle=workHandler({supabaseURL:'https://fixture.supabase.co',publishableKey:'synthetic',providerEnabled:true,rpc,fetcher:authFetch})
 const start=Date.now(),submitted=await handle(request({action:'submit',id:'b'.repeat(64),operation:'organization',body}))
 assert.equal(submitted.status,202);const accepted=await submitted.json();assert.ok(Date.now()-start<20000)
 let paid=0,release
 const provider=new Promise(resolve=>release=resolve)
 const longWorker=runWork({rpc,key:'synthetic',fetcher:async()=>{paid++;await provider;return Response.json({id:'saved-provider',status:'completed',output:[]})},renewMs:1000})
 while(!paid)await new Promise(r=>setTimeout(r,10))
 const old=legacyHandler({supabaseURL:'https://fixture.supabase.co',publishableKey:'synthetic',providerEnabled:true,rpc,fetcher:authFetch,maxWaitMs:0})
 const oldCall=()=>old(new Request('https://fixture.supabase.co/functions/v1/journal-ai/organization',{method:'POST',headers:{Authorization:'Bearer synthetic.session.jwt','Content-Type':'application/json'},body:JSON.stringify(body)}))
 assert.equal((await oldCall()).status,503);assert.equal(paid,1)
 assert.equal((await runWork({rpc,key:'synthetic',fetcher:()=>assert.fail('A second worker replayed inference')})).state,'idle')
 const delay=Number(process.env.JOURNAL_LONG_TEST_MS??0)
 if(delay)await new Promise(r=>setTimeout(r,delay))
 // A new handler instance represents a different short HTTP invocation after caller loss.
 const reopened=workHandler({supabaseURL:'https://fixture.supabase.co',publishableKey:'synthetic',providerEnabled:true,rpc,fetcher:authFetch})
 assert.equal((await (await reopened(request({action:'poll',id:accepted.id}))).json()).state,'dispatching')
 release();assert.equal((await longWorker).state,'complete');assert.equal((await oldCall()).status,200)
 assert.equal((await (await reopened(request({action:'poll',id:accepted.id}))).json()).result.id,'saved-provider');assert.equal(paid,1)
 // A different stable caller ID aliases the same canonical input, across old and new wires.
 assert.equal((await (await handle(request({action:'submit',id:'c'.repeat(64),operation:'organization',body}))).json()).id,accepted.id)
 assert.equal(sql("select body::text from journal_private.service_work where user_id='"+owner+"' and id='"+accepted.id+"'"),'{}')
 // Supervised setup and failover use actual SQL fences and no real provider/media.
 await rpc('touch_journal_service',{p_id:watchdog,p_kind:'watchdog',p_host:'independent-host'})
 let voiceCalls=0
 const supervisor=createCallSupervisor({rpc,key:'synthetic',id:primary,hostGroup:'primary-host',attach:async id=>peer(id),closeMs:30,
  fetcher:async()=>{voiceCalls++;return Response.json({session:{id:'live_integration_'+voiceCalls},transport:{type:'webrtc',sdp:'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'}},{status:201})}})
 await supervisor.tick();await supervisor.setup({grant:{owner,sessionID,consentID},talkID:talk,payload:{session:{store:false}},clientLease:true})
 sql("update journal_private.call_controls set heartbeat=now()-interval '46 seconds' where user_id='"+owner+"'")
 const independent=createCallSupervisor({rpc,key:'synthetic',id:watchdog,kind:'watchdog',hostGroup:'independent-host',attach:async id=>peer(id),closeMs:30,fetcher:()=>assert.fail('Watchdog replayed call')})
 await independent.tick();assert.equal(sql("select state from journal_private.call_controls where user_id='"+owner+"'"),'closed');assert.equal(voiceCalls,1)
 await supervisor.shutdown()
 // A healthy primary must fail closed when its independent watchdog stops reporting.
 const next=createCallSupervisor({rpc,key:'synthetic',id:primary,hostGroup:'primary-host',attach:async id=>peer(id),closeMs:30,
  fetcher:async()=>Response.json({session:{id:'live_watchdog_loss'},transport:{type:'webrtc',sdp:'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'}},{status:201})})
 await next.tick();await next.setup({grant:{owner,sessionID,consentID},talkID:'b6060606-0606-4606-8606-060606060606',payload:{session:{store:false}},clientLease:false})
 sql("update journal_private.service_instances set heartbeat=now()-interval '31 seconds' where kind='watchdog'")
 await next.tick();assert.equal(sql("select state from journal_private.call_controls where provider_id='live_watchdog_loss'"),'closed')
 await next.shutdown()
 // Generic legacy content without proven day inventory must be retained, not broadly erased.
 assert.throws(()=>sql("insert into journal_internal.day_deletions(user_id,day_key,deleted,generation,request_id) values('"+owner+"','2026-11-28',true,1,gen_random_uuid())"))
 assert.equal(sql("select result->>'id' from journal_private.service_work where user_id='"+owner+"' and id='"+accepted.id+"'"),'saved-provider')
 // Synthetic fixture models explicit consumption/review of generic content; no production ACK/erasure is inferred.
 sql("update journal_private.service_work set body='{}',result=null where user_id='"+owner+"' and operation<>'talkOrganization'")
 const sources=[['c6060606-0606-4606-8606-060606060606','2026-11-27','d'.repeat(64)],['d6060606-0606-4606-8606-060606060606','2026-11-28','e'.repeat(64)]]
 for(const [sourceID,day,id] of sources){
  const payload={schemaVersion:4,conversationID:sourceID,revision:1,dayKey:day,startedAt:100,endedAt:110,state:'ended',transcript:'User: Synthetic original for '+day}
  sql("set role authenticated;select set_config('request.jwt.claims','{\"sub\":\""+owner+"\",\"role\":\"authenticated\"}',false);select public.checkpoint_session_conversation("+literal(payload)+",0)")
  const admitted=await handle(request({action:'submit',id,operation:'talkOrganization',body:{sessionID:sourceID,revision:1}}));assert.equal(admitted.status,202)
  const fields=Object.fromEntries(['wakeUp','studyHours','workHours','didRight','learned','forTomorrow','journal','didWrong','bedtime'].map(name=>[name,name==='journal'?'Synthetic saved day '+day:'']));fields.rating=null
  assert.equal((await runWork({rpc,key:'synthetic',fetcher:async()=>Response.json({id:'saved_'+sourceID,status:'completed',output:[{content:[{type:'output_text',text:JSON.stringify(fields)}]}]})})).state,'complete')
 }
 sql("insert into journal_internal.day_deletions(user_id,day_key,deleted,generation,request_id) values('"+owner+"','2026-11-27',true,1,gen_random_uuid())")
 assert.equal(sql("select count(*) from journal_private.service_work where user_id='"+owner+"' and id='"+sources[0][2]+"' and result is not null"),'0')
 assert.equal(sql("select count(*) from journal_private.service_work where user_id='"+owner+"' and id='"+sources[1][2]+"' and result is not null"),'1')
})
