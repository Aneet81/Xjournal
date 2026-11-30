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
  assert.equal(rejected.status,503);assert.ok(! (await rejected.text()).includes(env.OPENAI_API_KEY));assert.ok(rpcCalls>=2)
 }finally{await service.shutdown()}
})
