import {fork} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'
import http from 'node:http'
import net from 'node:net'
import {once} from 'node:events'
import WebSocket,{WebSocketServer} from 'ws'
import {startJournalService} from '../journal-service.mjs'
import {attachSideband} from '../service-sideband.mjs'
import {createHandler as voiceHandler} from '../../../supabase/functions/gpt-live-webrtc/handler.mjs'
import {createHandler as workHandler} from '../../../supabase/functions/journal-work/handler.mjs'
import {supervisorClient} from '../../../supabase/functions/_shared/supervisor-client.mjs'
import {createServiceRPC} from '../../../supabase/functions/_shared/service-rpc.mjs'
import {OPENAI_PROJECT_ID} from '../../../supabase/functions/_shared/openai-project.mjs'
import {DAY_FIELDS} from '../get-day.mjs'

// Real application handlers, HTTP and sideband sockets; synthetic identity/database/model.
// This proves application wiring, never model reasoning, acoustic output or SQL/RLS behavior.
export const A={owner:'11111111-1111-4111-8111-111111111111',sessionID:'22222222-2222-4222-8222-222222222222',consentID:'33333333-3333-4333-8333-333333333333'}
export const B={owner:'77777777-7777-4777-8777-777777777777',sessionID:'88888888-8888-4888-8888-888888888888',consentID:'99999999-9999-4999-8999-999999999999'}
const sdp='v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
const bearer=account=>'Bearer '+account.owner+'.synthetic.signature'
const flush=()=>new Promise(r=>setImmediate(r))
export async function until(predicate){for(let i=0;i<200;i++){if(predicate())return;await new Promise(r=>setTimeout(r,5))}assert.fail('Local simulation timed out')}
async function freePort(){const s=net.createServer();s.listen(0,'127.0.0.1');await once(s,'listening');const p=s.address().port;await new Promise(r=>s.close(r));return p}
function record(date,journal){return {status:'found',fields:Object.fromEntries(DAY_FIELDS.map(k=>[k,k==='dayKey'?date:k==='journal'?journal:k==='rating'||k==='ratingNumber'?null:''])),revision:'1',cloudUpdatedAt:'2026-12-05T12:00:00Z'}}

export async function simulation(t,{enabled=true,accounts=[A,B],delayRead=0,sqlRPC,background=false,separatePrimary=false,providerPrefix='live_sim_'}={}){
 const identities=new Map(accounts.map(account=>[bearer(account),account]))
 const traffic={httpRequestBytes:0,httpResponseBytes:0,wsSentBytes:0,wsReceivedBytes:0,rpcs:0}
 const loopbackFetch=globalThis.fetch
 const calls=new Map(),peers=new Map(),sent=[],payloads=[],reads=[],errors=[]
 const records=new Map([[A.owner+':2000-02-29',record('2000-02-29','Synthetic tulip entry.')],
  [A.owner+':2000-02-28',record('2000-02-28','Synthetic paper cranes entry.')],
  [B.owner+':2000-02-27',record('2000-02-27','Other synthetic account only.')]])
 for(const account of accounts)if(account.marker)records.set(account.owner+':2000-02-29',record('2000-02-29',account.marker))
 let openGate,openWaiting=0
 let valid=true,providerCalls=0,providerWorkCalls=0,reservations=0,setupClaims=0,holdRead,readStarted=false,service,lastActive=0,child
 const reply=(res,status,value)=>{res.writeHead(status,{'Content-Type':'application/json'});const body=value===undefined?undefined:JSON.stringify(value);traffic.httpResponseBytes+=Buffer.byteLength(body??'');res.end(body)}
 const fixture=http.createServer(async(req,res)=>{try{
  let body='';for await(const part of req)body+=part
  const params=body?JSON.parse(body):{},path=new URL(req.url,'http://fixture').pathname
  traffic.httpRequestBytes+=Buffer.byteLength(body)
  const account=identities.get(req.headers.authorization)
  if(path==='/auth/v1/user')return reply(res,valid&&account?200:401,{id:account?.owner,email_confirmed_at:'synthetic'})
  if(path==='/rest/v1/hwmt_backend_settings')return reply(res,200,[{ai_consent_version:1,ai_consent_id:account.consentID}])
  if(path==='/v1/live/sessions'){
   assert.equal(req.headers.authorization,'Bearer synthetic-provider');providerCalls++;payloads.push(params)
   return reply(res,201,{session:{id:providerPrefix+providerCalls},transport:{type:'webrtc',sdp}})
  }
  if(path==='/v1/responses'){
   assert.equal(req.headers.authorization,'Bearer synthetic-provider')
   providerWorkCalls++
   await new Promise(r=>setTimeout(r,6000))
   const fields=Object.fromEntries(['wakeUp','studyHours','workHours','didRight','learned','forTomorrow','journal','didWrong','bedtime'].map(name=>[name,name==='journal'?'Synthetic saved result':'']))
   return reply(res,200,{id:'output_'+req.headers['x-client-request-id'],status:'completed',output:[{content:[{type:'output_text',text:JSON.stringify({...fields,rating:null})}]}]})
  }
  const name=path.split('/').at(-1)
  if(name==='is_journal_owner')return reply(res,200,true)
  if(name==='journal_gateway_access')return reply(res,200,{...account,expiresAt:Date.now()+600000})
  assert.equal(req.headers.apikey,'synthetic-role','Server RPC must use the server credential')
  traffic.rpcs++
  if(sqlRPC){try{return reply(res,200,await sqlRPC(name,params))}catch{return reply(res,503,{error:'Synthetic SQL refused'})}}
  const c=calls.get(params.p_talk?.toLowerCase())
  switch(name){
   case 'claim_journal_work':return reply(res,200,null)
   case 'journal_service_readiness':return reply(res,200,{allowNew:true})
   case 'touch_journal_service':return reply(res,204)
   case 'begin_journal_call':{
    reservations++;const owner=[...identities.values()].find(x=>x.owner===params.p_owner)
    assert.ok(valid&&owner&&owner.sessionID===params.p_session&&owner.consentID===params.p_consent)
    const row={user_id:owner.owner,talk_id:params.p_talk.toLowerCase(),session_id:owner.sessionID,consent_id:owner.consentID,
     claim:params.p_talk,setup_claim:params.p_talk,controller:params.p_controller,client_lease:true,state:'starting',
     voice_reservation:params.p_talk,voice_deadline:new Date(Date.now()+600000).toISOString()}
    calls.set(row.talk_id,row);return reply(res,200,row)
   }
   case 'update_journal_call':
    assert.ok(c&&c.user_id===params.p_owner&&c.claim===params.p_claim)
    if(params.p_action==='open'&&openGate){openWaiting++;await openGate;openWaiting--}
    if(c.final)return reply(res,200,false)
    if(params.p_action==='provider')c.provider_id=params.p_provider
    if(['open','closing','unknown','rejected'].includes(params.p_action))c.state=params.p_action
    return reply(res,200,true)
   case 'journal_call_state':return reply(res,200,{valid:valid&&c?.user_id===params.p_owner&&c?.claim===params.p_claim,state:c?.state})
   case 'pulse_journal_call':
    if(!valid||c?.user_id!==params.p_owner||c.session_id!==params.p_session||c.consent_id!==params.p_consent)return reply(res,403,{error:'Synthetic access denied'})
    if(params.p_close&&['starting','open'].includes(c.state))c.state='closing';return reply(res,200,{state:c.state})
   case 'record_journal_call_terminal':
    assert.ok(c?.user_id===params.p_owner&&c.provider_id===params.p_provider&&c.setup_claim===params.p_setup)
    c.state='closed';c.final=true;c.seconds=params.p_seconds;return reply(res,200,true)
   case 'read_live_journal_day':
    readStarted=true;reads.push({...params});if(holdRead)await holdRead;if(delayRead)await new Promise(r=>setTimeout(r,delayRead))
    if(!valid||c?.state!=='open'||c.user_id!==params.p_owner||c.claim!==params.p_claim||c.session_id!==params.p_session||c.consent_id!==params.p_consent||c.provider_id!==params.p_provider)return reply(res,200,{status:'access_denied'})
    return reply(res,200,records.get(params.p_owner+':'+params.p_date)??{status:'not_found'})
   default:assert.fail('Unexpected synthetic RPC '+name)
  }
 }catch(error){errors.push(error);if(!res.destroyed)reply(res,500,{error:'Synthetic fixture rejected'})}})
 const send=(peer,event)=>{const message=JSON.stringify(event);traffic.wsSentBytes+=Buffer.byteLength(message);peer.send(message)}
 const sockets=new WebSocketServer({server:fixture})
 sockets.on('connection',(peer,req)=>{
  const id=req.url.split('/').at(-2);peers.set(id,peer);peer.once('close',()=>{if(peers.get(id)===peer)peers.delete(id)})
  peer.on('message',bytes=>{traffic.wsReceivedBytes+=bytes.length;const event=JSON.parse(bytes);sent.push({id,...event})
   if(event.type==='session.close')send(peer,{type:'session.closed',session:{id},usage:{seconds:3}})
  })
 })
 fixture.listen(0,'127.0.0.1');await once(fixture,'listening')
 const fixtureOrigin='http://127.0.0.1:'+fixture.address().port
 const secret='synthetic-control-secret-'.repeat(3),port=await freePort(),serviceOrigin='http://127.0.0.1:'+port
 const network=async(url,init)=>{
  const u=new URL(url)
  assert.ok(['fixture.supabase.co','api.openai.com','primary.example.invalid'].includes(u.hostname),'No external network is allowed')
  return loopbackFetch((u.hostname==='primary.example.invalid'?serviceOrigin:fixtureOrigin)+u.pathname+u.search,init)
 }
 const env={JOURNAL_SERVICE_ENABLED:'1',JOURNAL_SERVICE_KIND:'supervisor',JOURNAL_SERVICE_HOST_GROUP:'synthetic-host',XJOURNAL_TALK_OPENAI_ENABLED:'1',
  SUPABASE_URL:'https://fixture.supabase.co',SUPABASE_SERVICE_ROLE_KEY:'synthetic-role',OPENAI_API_KEY:'synthetic-provider',OPENAI_PROJECT_ID,
  JOURNAL_SERVICE_SECRET:secret,JOURNAL_RESPONSES_ENABLED:enabled?'1':'0',BIND_HOST:'127.0.0.1',PORT:String(port)}
 const crashPrimary=async()=>{
  if(!child)return
  const process=child;child=null
  const exit=once(process,'exit')
  process.kill('SIGKILL')
  await exit
 }
 const stop=async()=>{if(service){const current=service;service=null;await current.shutdown();lastActive=current.supervisor.activeCount}}
 t.after(async()=>{await crashPrimary();await stop();for(const peer of sockets.clients)peer.terminate();await new Promise(r=>sockets.close(r));fixture.closeAllConnections();await new Promise(r=>fixture.close(r));assert.deepEqual(errors,[])})
 const attach=(id,key,options)=>attachSideband(id,key,{...options,dial:(url,options)=>{
  const u=new URL(url);assert.equal(u.hostname,'api.openai.com');return new WebSocket('ws://127.0.0.1:'+fixture.address().port+u.pathname,options)
 }})
 const manual={setInterval(){return 1},clearInterval(){}}
 if(separatePrimary){
  child=fork(fileURLToPath(new URL('./capacity-primary-child.mjs',import.meta.url)),[],{
   env:{PATH:process.env.PATH},execArgv:[],stdio:['ignore','inherit','inherit','ipc'],
  })
  const result=Promise.race([once(child,'message'),once(child,'exit').then(()=>{throw Error('Primary child exited during setup')})])
  child.send({env,fixturePort:fixture.address().port})
  const [message]=await result
  assert.equal(message,'ready')
  service=await startJournalService({...env,JOURNAL_SERVICE_KIND:'watchdog',JOURNAL_SERVICE_HOST_GROUP:'sql-watchdog',PORT:String(await freePort())},
   {fetcher:network,scheduler:manual,attach})
 }else{
  service=await startJournalService(env,{fetcher:network,scheduler:background?undefined:manual,attach})
 }
 const edge=voiceHandler({supabaseURL:env.SUPABASE_URL,publishableKey:'synthetic-public',providerEnabled:true,openAIKey:'synthetic-provider',fetcher:network,
  claimSetup:async()=>{setupClaims++;return true},closeUnarmed:async()=>assert.fail('Unexpected unarmed provider'),
  createSession:supervisorClient({url:'https://primary.example.invalid',secret,fetcher:network})})
 const control=workHandler({supabaseURL:env.SUPABASE_URL,publishableKey:'synthetic-public',providerEnabled:true,fetcher:network,
  rpc:createServiceRPC({base:env.SUPABASE_URL,key:'synthetic-role',fetcher:network})})
 let next=0
 const request=(account,payload)=>control(new Request('https://fixture.supabase.co/functions/v1/journal-work',{method:'POST',headers:{Authorization:bearer(account),'Content-Type':'application/json'},body:JSON.stringify(payload)}))
 return {request,traffic,crashPrimary,get openWaiting(){return openWaiting},holdOpen(){let release;openGate=new Promise(r=>release=r);t.after(release);return release},get activeCount(){return service?.supervisor.activeCount??lastActive},tick:()=>service.supervisor.tick(),calls,reads,sent,payloads,peers,stop,revoke(){valid=false},hold(){let release;holdRead=new Promise(r=>release=r);return release},get readStarted(){return readStarted},
  get providerWorkCalls(){return providerWorkCalls},get providerCalls(){return providerCalls},get reservations(){return reservations},get setupClaims(){return setupClaims},
  async setup(account=A,{capable=true,talkID='44444444-4444-4444-8444-'+String(++next).padStart(12,'0')}={}){
   const result=await edge(new Request('https://fixture.supabase.co/functions/v1/gpt-live-webrtc',{method:'POST',headers:{Authorization:bearer(account),'Content-Type':'application/json'},
    body:JSON.stringify({talkID,sdp,instructions:'Keep the existing opening.',input:[{content:[{text:'Synthetic current-day opening context.'}]}],...(capable?{responses:{version:1,timeZone:'America/New_York'}}:{})})}))
   return {status:result.status,answer:await result.json(),talkID,account}
  },
  async end(call){
   const response=await request(call.account,{action:'pulse',talkID:call.talkID,close:true})
   assert.equal(response.status,200);await service.supervisor.tick();await until(()=>!peers.has(call.answer.session.id))
  },
  async revokeAndClose(call){valid=false;await service.supervisor.tick();await until(()=>calls.get(call.talkID)?.final)},
  emit(call,event){send(peers.get(call.answer.session.id),event)},
  async lookup(call,date,index){
   const d='delegation_'+index,r='response_'+index,id='call_'+index
   const emit=event=>send(peers.get(call.answer.session.id),event)
   const event=inner=>({type:'response.event',delegation_id:d,event:inner})
   emit({type:'session.delegation.created',delegation:{id:d,target:'responses',response_id:r}})
   emit(event({type:'response.created',response:{id:r}}))
   emit(event({type:'response.output_item.done',item:{type:'function_call',call_id:id,name:'get_day',arguments:JSON.stringify({date})}}))
   emit(event({type:'response.completed',response:{id:r,output:[]}}))
   await until(()=>sent.some(e=>e.id===call.answer.session.id&&e.item?.call_id===id)&&sent.filter(e=>e.id===call.answer.session.id&&e.type==='response.create').length>=index)
   const output=JSON.parse(sent.find(e=>e.id===call.answer.session.id&&e.item?.call_id===id).item.output)
   // Script only the provider completion. This is not an assertion about model speech.
   emit(event({type:'response.created',response:{id:r+'_answer'}}))
   emit(event({type:'response.completed',response:{id:r+'_answer',output:[]}}))
   await flush();await new Promise(r=>setTimeout(r,10));return output
  },
 }
}
