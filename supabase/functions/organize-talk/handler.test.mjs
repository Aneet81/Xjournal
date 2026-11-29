import test from 'node:test'
import assert from 'node:assert/strict'
import {createHandler,completedResult} from './handler.mjs'
const owner='11111111-1111-4111-8111-111111111111',sessionID='22222222-2222-4222-8222-222222222222',consentID='33333333-3333-4333-8333-333333333333',talkID='44444444-4444-4444-8444-444444444444'
function fixture({consent=true,state='complete'}={}){
 const calls=[]
 const handler=createHandler({supabaseURL:'https://fixture.supabase.co',publishableKey:'synthetic',providerEnabled:true,maxWaitMs:0,
  fetcher:async url=>{
   const path=new URL(url).pathname
   if(path.endsWith('/user'))return Response.json({id:owner,email_confirmed_at:'yes'})
   if(path.endsWith('/is_journal_owner'))return Response.json(true)
   if(path.endsWith('/journal_gateway_access'))return Response.json({owner,sessionID,expiresAt:Date.now()+60000})
   if(path.endsWith('/hwmt_backend_settings'))return Response.json(consent?[{ai_consent_version:1,ai_consent_id:consentID}]:[])
   assert.fail('Organizer made inline provider request')
  },rpc:async(name,p)=>{calls.push({name,p});if(name==='enqueue_journal_work')return {id:p.p_id,state};return {id:p.p_id,state,result:state==='complete'?{id:'saved',status:'completed',output:[]}:null}}})
 return {calls,call:(value={sessionID:talkID,revision:7})=>handler(new Request('https://fixture.invalid',{method:'POST',headers:{Authorization:'Bearer synthetic.session.jwt','Content-Type':'application/json'},body:JSON.stringify(value)}))}
}
test('old Talk request enqueues only acknowledged identity for the same durable worker',async()=>{
 const f=fixture();assert.equal((await f.call()).status,200)
 assert.equal(f.calls[0].p.p_operation,'talkOrganization');assert.deepEqual(f.calls[0].p.p_body,{sessionID:talkID,revision:7})
 const id=f.calls[0].p.p_id;assert.equal((await f.call()).status,200);assert.equal(f.calls[2].p.p_id,id)
})
test('no consent or malformed identity cannot enqueue',async()=>{
 const denied=fixture({consent:false});assert.equal((await denied.call()).status,403);assert.equal(denied.calls.length,0)
 for(const value of [{sessionID:talkID,revision:0},{sessionID:talkID,revision:7,transcript:'Client substitution'},{sessionID:'invalid',revision:7}]){
  const f=fixture();assert.equal((await f.call(value)).status,400);assert.equal(f.calls.length,0)
 }
})
test('old Talk client timeout and unknown outcome retain the request without paid replay',async()=>{
 for(const state of ['dispatching','unknown'])assert.equal((await fixture({state}).call()).status,503)
})
test('shared saved-result decoder rejects incomplete, refusal and invalid field shape',()=>{
 for(const value of [{status:'incomplete'}, {status:'completed',id:'x',output:[{content:[{type:'refusal'}]}]}, {status:'completed',id:'x',output:[{content:[{type:'output_text',text:'{}'}]}]}])assert.equal(completedResult(value),null)
})
