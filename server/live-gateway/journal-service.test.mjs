import test from 'node:test'
import assert from 'node:assert/strict'
import net from 'node:net'
import {once} from 'node:events'
import {startJournalService} from './journal-service.mjs'
import {OPENAI_PROJECT_ID} from '../../supabase/functions/_shared/openai-project.mjs'
async function freePort(){const server=net.createServer();server.listen(0,'127.0.0.1');await once(server,'listening');const port=server.address().port;await new Promise(r=>server.close(r));return port}
function environment(port){return {JOURNAL_SERVICE_ENABLED:'1',JOURNAL_SERVICE_KIND:'supervisor',JOURNAL_SERVICE_HOST_GROUP:'synthetic-host',XJOURNAL_TALK_OPENAI_ENABLED:'1',SUPABASE_URL:'https://fixture.supabase.co',SUPABASE_SERVICE_ROLE_KEY:'synthetic-server-role',OPENAI_API_KEY:'synthetic-provider',OPENAI_PROJECT_ID,JOURNAL_SERVICE_SECRET:'synthetic-control-secret-'.repeat(3),BIND_HOST:'127.0.0.1',PORT:String(port)}}
test('managed service startup is explicit and rejects unsafe/missing configuration',async()=>{
 const env=environment(9000)
 for(const patch of [{JOURNAL_SERVICE_ENABLED:'0'},{OPENAI_PROJECT_ID:'wrong'},{JOURNAL_SERVICE_HOST_GROUP:''},{JOURNAL_SERVICE_SECRET:'short'},{XJOURNAL_TALK_OPENAI_ENABLED:'0'},{SUPABASE_URL:'http://mac.local'},{RAILWAY_PROJECT_ID:'synthetic',RAILWAY_REPLICA_REGION:'us-west2'}])await assert.rejects(startJournalService({...env,...patch}))
})
test('private service requires its server secret and never dispatches for an unreserved setup',async()=>{
 const env=environment(await freePort());let rpcCalls=0,now=1000
 const service=await startJournalService(env,{now:()=>now,fetcher:async url=>{assert.equal(new URL(url).host,'fixture.supabase.co');rpcCalls++;return new URL(url).pathname.endsWith('/touch_journal_service')?new Response(null,{status:204}):Response.json(null)},attach:()=>assert.fail('Unreserved call attached')})
 const origin='http://127.0.0.1:'+env.PORT
 try {
  assert.equal((await fetch(origin+'/healthz')).status,200)
  assert.deepEqual(await (await fetch(origin+'/healthz')).json(),{healthy:true})
  assert.equal((await fetch(origin+'/healthz?secret=invalid')).status,401)
  assert.equal((await fetch(origin+'/ready')).status,401)
  assert.equal((await fetch(origin+'/ready',{headers:{'X-Journal-Service-Secret':env.JOURNAL_SERVICE_SECRET}})).status,200)
  const rejected=await fetch(origin+'/setup',{method:'POST',headers:{'Content-Type':'application/json','X-Journal-Service-Secret':env.JOURNAL_SERVICE_SECRET},body:JSON.stringify({grant:{owner:'11111111-1111-4111-8111-111111111111',sessionID:'22222222-2222-4222-8222-222222222222',consentID:'33333333-3333-4333-8333-333333333333'},talkID:'44444444-4444-4444-8444-444444444444',payload:{}})})
  now+=15001;assert.equal((await fetch(origin+'/healthz')).status,503)
  assert.equal((await fetch(origin+'/ready',{headers:{'X-Journal-Service-Secret':env.JOURNAL_SERVICE_SECRET}})).status,503)
  assert.equal(rejected.status,503);assert.ok(! (await rejected.text()).includes(env.OPENAI_API_KEY));assert.equal(rpcCalls,1) // Disabled Responses rejects before any reservation RPC.
 }finally{await service.shutdown()}
})

function deferred(){let resolve,reject;const promise=new Promise((yes,no)=>{resolve=yes;reject=no});return {promise,resolve,reject}}
async function drainingFixture({phase='provider',claimFails=false,finishFailures=0}={}) {
 const env=environment(await freePort()),owner='11111111-1111-4111-8111-111111111111';
 const gates=Object.fromEntries(['claim','provider','finish','tick'].map(name=>[name,deferred()]));
 const entered=Object.fromEntries(['claim','provider','finish','tick'].map(name=>[name,deferred()]));
 for(const [name,gate] of Object.entries(gates))if(name!==phase)gate.resolve();
 let fire,cleared=false,claims=0,providerCalls=0,saves=0,currentChecks=0,touches=0,finishAttempts=0;
 const body={model:'gpt-6-luna',store:false,instructions:'Synthetic shutdown check',input:'Synthetic original',text:{format:{type:'json_schema',strict:true,name:'full_session_journal',schema:{type:'object'}}}};
 const service=await startJournalService(env,{scheduler:{setInterval(callback,ms){assert.equal(ms,5000);fire=callback;return 'service-poll'},clearInterval(token){assert.equal(token,'service-poll');cleared=true}},fetcher:async(url,init)=>{
  if(String(url)==='https://api.openai.com/v1/responses'){
   providerCalls++;entered.provider.resolve();await gates.provider.promise;
   return Response.json({id:'synthetic-saved-answer',status:'completed',output:[]});
  }
  assert.equal(new URL(url).host,'fixture.supabase.co');const name=new URL(url).pathname.split('/').at(-1);
  if(name==='touch_journal_service'){if(++touches>1){entered.tick.resolve();await gates.tick.promise}return new Response(null,{status:204})}
  if(name==='claim_journal_work'){
   claims++;entered.claim.resolve();await gates.claim.promise;
   if(claimFails)throw Error('Synthetic claim outage');
   if(claims>1)return Response.json(null);
   return Response.json({user_id:owner,id:'a'.repeat(64),claim:owner,operation:'organization',body});
  }
  if(name==='dispatch_journal_work')return Response.json({operation:'organization',body});
  if(name==='journal_work_current'){currentChecks++;return Response.json(true)}
  if(name==='finish_journal_work'){
   entered.finish.resolve();await gates.finish.promise;finishAttempts++;if(finishFailures-->0)throw Error('Synthetic result-save outage');
   assert.equal(JSON.parse(init.body).p_result.id,'synthetic-saved-answer');saves++;return Response.json(true);
  }
  assert.fail('Unexpected RPC '+name);
 },attach:()=>assert.fail('Text-only shutdown fixture')});
 return {service,env,gates,entered,fire:()=>fire(),get cleared(){return cleared},get claims(){return claims},get providerCalls(){return providerCalls},get saves(){return saves},get finishAttempts(){return finishAttempts},get currentChecks(){return currentChecks},async cleanup(){for(const gate of Object.values(gates))gate.resolve();await service.shutdown()}};
}
for(const phase of ['claim','provider','finish'])test('shutdown waits for accepted work at '+phase+' and saves the same answer once',async()=>{
 const f=await drainingFixture({phase,finishFailures:phase==='finish'?1:0});
 try {
  f.fire();await f.entered[phase].promise;
  let stopped=false;const closing=f.service.shutdown().then(()=>stopped=true);
  await new Promise(resolve=>setImmediate(resolve));assert.equal(stopped,false,'Shutdown abandoned accepted '+phase);
  assert.equal(f.cleared,true);f.fire();assert.equal(f.claims,1,'Draining launched another claim');
  f.gates[phase].resolve();await closing;
  assert.equal(stopped,true);assert.equal(f.providerCalls,1);assert.equal(f.saves,1);assert.equal(f.service.server.listening,false);assert.equal(f.finishAttempts,phase==='finish'?2:1);
 }finally{await f.cleanup()}
});
test('shutdown is shared, preserves work renewal and settles a failed in-flight claim',async t=>{
 const f=await drainingFixture({phase:'provider'});
 try {
  t.mock.timers.enable({apis:['setInterval']});
  f.fire();await f.entered.provider.promise;
  const first=f.service.shutdown(),second=f.service.shutdown();assert.equal(first,second);
  const before=f.currentChecks;t.mock.timers.tick(15000);await new Promise(resolve=>setImmediate(resolve));
  assert.ok(f.currentChecks>before,'Draining stopped accepted-work renewal');
  f.gates.provider.resolve();await first;assert.equal(f.saves,1);assert.equal(f.providerCalls,1);
 }finally{await f.cleanup();t.mock.timers.reset()}
 const failed=await drainingFixture({phase:'claim',claimFails:true});
 try{failed.fire();await failed.entered.claim.promise;const closing=failed.service.shutdown();failed.gates.claim.reject(Error('Synthetic claim failure'));await closing;assert.equal(failed.providerCalls,0);assert.equal(failed.service.server.listening,false)}finally{await failed.cleanup()}
});

test('shutdown settles an in-flight failing controller tick before closing the listener',async()=>{
 const f=await drainingFixture({phase:'tick'});
 try {
  f.fire();await f.entered.tick.promise;
  let stopped=false;const closing=f.service.shutdown().then(()=>stopped=true);
  await new Promise(resolve=>setImmediate(resolve));assert.equal(stopped,false);
  f.fire();assert.equal(f.claims,1);
  f.gates.tick.reject(Error('Synthetic controller outage'));await closing;
  assert.equal(f.saves,1);assert.equal(f.providerCalls,1);assert.equal(f.service.server.listening,false);
 }finally{await f.cleanup()}
});
