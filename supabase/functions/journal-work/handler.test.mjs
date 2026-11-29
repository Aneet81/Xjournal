import test from 'node:test'
import assert from 'node:assert/strict'
import {createHandler} from './handler.mjs'
import {supervisorClient} from '../_shared/supervisor-client.mjs'
import {createServiceRPC} from '../_shared/service-rpc.mjs'
const owners=['11111111-1111-4111-8111-111111111111','22222222-2222-4222-8222-222222222222'],sessionID='33333333-3333-4333-8333-333333333333',consentID='44444444-4444-4444-8444-444444444444'
const body={model:'gpt-6-luna',store:false,instructions:'Synthetic',input:'Original',text:{format:{type:'json_schema',strict:true,name:'full_session_journal',schema:{type:'object'}}}}
function fixture({owner=owners[0],consent=true,enabled=true}={}) {
 const calls=[]
 const handle=createHandler({supabaseURL:'https://fixture.supabase.co',publishableKey:'synthetic',providerEnabled:enabled,
  fetcher:async url=>{const path=new URL(url).pathname
   if(path.endsWith('/user'))return Response.json({id:owner,email_confirmed_at:'yes'})
   if(path.endsWith('/is_journal_owner'))return Response.json(true)
   if(path.endsWith('/journal_gateway_access'))return Response.json({owner,sessionID,expiresAt:Date.now()+60000})
   if(path.endsWith('/hwmt_backend_settings'))return Response.json(consent?[{ai_consent_version:1,ai_consent_id:consentID}]:[])
   assert.fail('Short Edge handler attempted a provider connection')
  },rpc:async(name,p)=>{calls.push({name,p});if(name==='journal_service_readiness')return {durableWork:1,supervisedCalls:1,allowNew:true};assert.equal(p.p_owner,owner);assert.equal(p.p_session,sessionID);assert.equal(p.p_consent,consentID);return {id:p.p_id,state:'queued'}}})
 return {calls,call:(value,headers={})=>handle(new Request('https://fixture.supabase.co/functions/v1/journal-work',{method:'POST',headers:{Authorization:'Bearer synthetic.session.jwt','Content-Type':'application/json',...headers},body:JSON.stringify(value)}))}
}
test('two accounts submit and poll through the same scoped short request without inference',async()=>{
 for(const owner of owners){const f=fixture({owner});assert.equal((await f.call({action:'submit',id:'a'.repeat(64),operation:'organization',body})).status,202);assert.equal((await f.call({action:'poll',id:'a'.repeat(64)})).status,200);assert.deepEqual(f.calls.map(x=>x.name),['enqueue_journal_work','read_journal_work'])}
})
test('clients cannot choose an owner, source text for Talk, or override operation contracts',async()=>{
 for(const payload of [{action:'submit',id:'a'.repeat(64),operation:'organization',body,p_owner:owners[1]}, {action:'submit',id:'a'.repeat(64),operation:'talkOrganization',body:{sessionID,revision:1,transcript:'Substituted'}}, {action:'submit',id:'a'.repeat(64),operation:'organization',body:{...body,model:'other'}}]){const f=fixture();assert.equal((await f.call(payload)).status,400);assert.equal(f.calls.length,0)}
})
test('consent and operational stop gate admission; status and close stay available',async()=>{
 const denied=fixture({consent:false});assert.equal((await denied.call({action:'poll',id:'a'.repeat(64)})).status,403);assert.equal(denied.calls.length,0)
 const held=fixture({enabled:false});assert.equal((await held.call({action:'submit',id:'a'.repeat(64),operation:'organization',body})).status,503)
 assert.equal((await held.call({action:'poll',id:'a'.repeat(64)})).status,200)
 const capabilities=await (await held.call({action:'capabilities'})).json();assert.equal(capabilities.allowNew,false)
 assert.equal((await held.call({action:'pulse',talkID:sessionID,close:true})).status,200)
})
test('private supervision rejects personal-network origins and never puts service credentials in client payloads',async()=>{
 for(const url of ['https://owner.example.ts.net','http://127.0.0.1','https://mac.local'])assert.throws(()=>supervisorClient({url,secret:'x'.repeat(40)}))
 let sent
 const create=supervisorClient({url:'https://control.example.com',secret:'x'.repeat(40),fetcher:async(url,init)=>{sent={url:String(url),init};return Response.json({supervised:true},{status:201})}})
 const r=await create({talkID:sessionID},AbortSignal.timeout(1000));assert.equal(r.status,201);assert.equal(sent.url,'https://control.example.com/setup');assert.ok(!sent.init.body.includes('x'.repeat(40)))
})
test('one RPC connector bounds bodies and keeps modern server keys out of bearer headers',async()=>{
 for(const key of ['synthetic.jwt.server','sb_secret_synthetic']){
  const rpc=createServiceRPC({base:'https://fixture.supabase.co',key,fetcher:async(url,init)=>{assert.equal(new URL(url).pathname,'/rest/v1/rpc/read_journal_work');assert.equal(init.headers.apikey,key);assert.equal(init.headers.Authorization,key.startsWith('sb_secret_')?undefined:'Bearer '+key);return Response.json({state:'complete'})}})
  assert.equal((await rpc('read_journal_work',{})).state,'complete')
 }
})
