import test from 'node:test'
import assert from 'node:assert/strict'
import {createHandler} from './handler.mjs'
const owner='11111111-1111-4111-8111-111111111111',sessionID='22222222-2222-4222-8222-222222222222',consentID='33333333-3333-4333-8333-333333333333'
const body=(operation='organization')=>({model:operation==='dayMemoryEvidence'?'gpt-4o-mini':'gpt-6-luna',store:false,instructions:'Synthetic',input:'Original synthetic',text:{format:{type:'json_schema',strict:true,name:{organization:'full_session_journal',reflection:'mirror_daily_finding',dayMemoryEvidence:'single_day_memory'}[operation],schema:{type:'object'}}}})
function fixture({account=owner,state='complete',consent=true,providerEnabled=true}={}) {
 const calls=[];let admitted
 const handler=createHandler({supabaseURL:'https://fixture.supabase.co',publishableKey:'synthetic',providerEnabled,maxWaitMs:0,
  fetcher:async url=>{
   const path=new URL(url).pathname
   if(path.endsWith('/user'))return Response.json({id:account,email_confirmed_at:'yes'})
   if(path.endsWith('/is_journal_owner'))return Response.json(true)
   if(path.endsWith('/journal_gateway_access'))return Response.json({owner:account,sessionID,expiresAt:Date.now()+60000})
   if(path.endsWith('/hwmt_backend_settings'))return Response.json(consent?[{ai_consent_version:1,ai_consent_id:consentID}]:[])
   assert.fail('Compatibility handler made a provider request')
  },
  rpc:async(name,p)=>{
   calls.push(name);assert.equal(p.p_owner,account);assert.equal(p.p_session,sessionID);assert.equal(p.p_consent,consentID)
   if(name==='enqueue_journal_work'){admitted=p;return {id:p.p_id,state}}
   assert.equal(name,'read_journal_work');assert.equal(p.p_id,admitted.p_id)
   return {id:p.p_id,state,result:state==='complete'?{id:'saved',status:'completed',output:[]}:null}
  }})
 return {calls,admitted:()=>admitted,call:(operation='organization',payload=body(operation),path='/functions/v1/journal-ai',extra={})=>handler(new Request('https://fixture.invalid'+path,{method:'POST',headers:{Authorization:'Bearer synthetic.session.jwt','Content-Type':'application/json',...(operation?{'X-Journal-Operation':operation}:{}),...extra},body:JSON.stringify(payload)}))}
}
test('all accounts and supported operations use the same durable worker without inline inference',async()=>{
 for(const account of [owner,'44444444-4444-4444-8444-444444444444'])for(const operation of ['organization','reflection','dayMemoryEvidence']){
  const f=fixture({account});assert.equal((await f.call(operation)).status,200);assert.deepEqual(f.calls,['enqueue_journal_work','read_journal_work'])
 }
})
test('old operation URL and new header are compatible inputs to identical persisted work',async()=>{
 const f=fixture();assert.equal((await f.call()).status,200);const id=f.admitted().p_id
 assert.equal((await f.call(null,body(),'/functions/v1/journal-ai/organization')).status,200);assert.equal(f.admitted().p_id,id)
 assert.equal((await f.call('reflection',body('reflection'),'/functions/v1/journal-ai/organization')).status,400)
 assert.equal((await f.call('organization',body(),'/functions/v1/journal-ai?key=invalid')).status,400)
})
test('unknown paid work and long running work return a retry-safe hold rather than dispatch again',async()=>{
 for(const state of ['unknown','dispatching','queued','rejected']){
  const f=fixture({state});assert.equal((await f.call()).status,503);assert.equal(f.calls.filter(x=>x==='enqueue_journal_work').length,1)
 }
})
test('missing consent, provider substitution, tools and stop switch cannot enqueue',async()=>{
 for(const options of [{consent:false},{providerEnabled:false}]){const f=fixture(options);assert.ok([403,503].includes((await f.call()).status));assert.equal(f.calls.length,0)}
 for(const payload of [{...body(),model:'other'},{...body(),tools:[]},{...body(),background:true}]){const f=fixture();assert.equal((await f.call('organization',payload)).status,400);assert.equal(f.calls.length,0)}
})
test('retained UUID/hash headers accepted, invalid identities denied; durable canonical identity stays stable',async()=>{
 const f=fixture();let id
 for(const correlation of ['aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','a'.repeat(64)]){
  assert.equal((await f.call('organization',body(),'/functions/v1/journal-ai',{'X-Client-Request-Id':correlation})).status,200)
  id??=f.admitted().p_id;assert.equal(f.admitted().p_id,id)
 }
 assert.equal((await f.call('organization',body(),'/functions/v1/journal-ai',{'X-Client-Request-Id':'invalid'})).status,400)
})
test('retained legacy organization schema is only another wire input to the same worker',async()=>{
 const f=fixture(),old={...body(),model:'gpt-4o-mini',text:{format:{type:'json_schema',strict:true,name:'journal_sections',schema:{type:'object'}}}}
 assert.equal((await f.call(null,old,'/functions/v1/journal-ai/legacyOrganization')).status,200)
 assert.equal(f.admitted().p_operation,'legacyOrganization')
})
