import test from 'node:test'
import assert from 'node:assert/strict'
import {runWork} from './work-runner.mjs'
import {createCallSupervisor} from './call-supervisor.mjs'

const owner='11111111-1111-4111-8111-111111111111',talk='22222222-2222-4222-8222-222222222222'
const session='33333333-3333-4333-8333-333333333333',consent='44444444-4444-4444-8444-444444444444'
const controller='55555555-5555-4555-8555-555555555555',claim='66666666-6666-4666-8666-666666666666'
const body={model:'gpt-6-luna',store:false,instructions:'Synthetic only',input:'Original synthetic words',text:{format:{type:'json_schema',strict:true,name:'full_session_journal',schema:{type:'object'}}}}
const work={user_id:owner,id:'a'.repeat(64),claim,operation:'organization',body}
function workFixture({failRead=false,knownRejection=false,httpStatus,loseSave=false,precommitFailures=0}={}) {
 let state='queued',paid=0,finish=[];let release
 const waiting=new Promise(resolve=>release=resolve)
 const rpc=async(name,p)=>{
  if(name==='claim_journal_work'){if(state!=='queued')return null;state='leased';return work}
  if(name==='dispatch_journal_work'){state='dispatching';return {operation:'organization',body}}
  if(name==='journal_work_current')return state!=='complete'
  if(name==='finish_journal_work'){
   finish.push(p.p_state)
   if(p.p_state==='complete'&&precommitFailures-->0)throw Error('Synthetic precommit outage')
   if(state==='complete')return p.p_state==='complete'
   state=p.p_state
   if(loseSave&&p.p_state==='complete')throw Error('Lost saved acknowledgment')
   return true
  }
  assert.fail('Unexpected RPC '+name)
 }
 return {rpc,release,waiting,get state(){return state},get paid(){return paid},finish,
  fetcher:async(url,init)=>{
   assert.equal(state,'dispatching');assert.equal(url,'https://api.openai.com/v1/responses');assert.equal(init.headers['X-Client-Request-Id'],work.id);paid++
   await waiting
   if(httpStatus)return new Response('{}',{status:httpStatus})
   if(knownRejection)return new Response('{}',{status:429})
   if(failRead)return new Response(new ReadableStream({pull(c){c.error(Error('Synthetic body loss'))}}))
   return Response.json({id:'saved',status:'completed',output:[]})
  }}
}
test('long provider work outlives its submitting HTTP caller and another worker cannot replay',async()=>{
 const f=workFixture(),pending=runWork({...f,key:'synthetic'})
 while(!f.paid)await new Promise(r=>setImmediate(r))
 assert.equal(f.state,'dispatching')
 assert.equal((await runWork({...f,key:'synthetic'})).state,'idle')
 f.release();assert.equal((await pending).state,'complete');assert.equal(f.paid,1)
})
test('unknown body failure stays held while a definite rejection is retryable',async()=>{
 for(const [options,expected] of [[{failRead:true},'unknown'],[{knownRejection:true},'rejected']]){
  const f=workFixture(options);f.release()
  assert.equal((await runWork({...f,key:'synthetic'})).state,expected);assert.equal(f.paid,1);assert.equal(f.finish.at(-1),expected)
 }
})
test('provider server and timeout errors stay held without a second paid dispatch',async()=>{
 for(const httpStatus of [408,500,502,503,504]){
  const f=workFixture({httpStatus});f.release()
  assert.equal((await runWork({...f,key:'synthetic'})).state,'unknown')
  assert.equal((await runWork({...f,key:'synthetic'})).state,'idle')
  assert.deepEqual(f.finish,['unknown']);assert.equal(f.paid,1)
 }
})
test('lost durable completion acknowledgment cannot overwrite a saved result with unknown',async()=>{
 const f=workFixture({loseSave:true});f.release()
 assert.equal((await runWork({...f,key:'synthetic',persistPause:async()=>{}})).state,'complete');assert.equal(f.state,'complete');assert.equal(f.paid,1)
})
function channel(id,{confirm=true}={}) {
 const q=[];let wake,ended=false,closes=0
 const push=e=>{q.push(e);wake?.();wake=null}
 return {get closes(){return closes},push,
  events:{async *[Symbol.asyncIterator](){while(true){if(q.length){yield q.shift();continue}if(ended)return;await new Promise(r=>wake=r)}}},
  async closeSession(){closes++;if(confirm)push({type:'session.closed',sessionID:id,seconds:12})},
  dispose(){ended=true;wake?.();wake=null},drop(){ended=true;wake?.();wake=null},
 }
}
function callFixture({armFails=false,confirm=true,terminalFailures=0,loseTerminalAck=false,providerFailures=0,voiceDeadline,deadlineClock}={}) {
 const c={user_id:owner,talk_id:talk,session_id:session,consent_id:consent,controller,claim,setup_claim:claim,state:'starting',voice_reservation:claim,voice_deadline:voiceDeadline??new Date(Date.now()+600000).toISOString()}
 let record=null,paid=0,attached=0,authority=true,orphan=null;const peers=[]
 const rpc=async(name,p)=>{
  if(name==='touch_journal_service')return null
  if(name==='begin_journal_call'){if(record)return null;record={...c};return {...record}}
  if(name==='record_journal_call_terminal'){if(terminalFailures-->0)throw Error('Synthetic precommit outage');if(!record.provider_id){if(p.p_setup!==record.setup_claim)return false;record.provider_id=p.p_provider}if(record.provider_id!==p.p_provider)return false;record.state='closed';record.seconds=p.p_seconds;record.final=p.p_seconds!==undefined;if(loseTerminalAck){loseTerminalAck=false;throw Error('Lost terminal ack')}return true}
  if(name==='journal_call_state')return {state:record.state,valid:authority}
  if(name==='claim_orphan_journal_call'){const value=orphan;orphan=null;return value}
  if(name==='update_journal_call'){
   if(record.claim!==p.p_claim||record.state==='closed')return false
   if(p.p_action==='provider'){if(providerFailures-->0)throw Error('Provider write failed before commit');record.provider_id=p.p_provider}
   if(p.p_action==='open'&&armFails)return false
   if(['open','closing','closed','unknown','rejected'].includes(p.p_action))record.state=p.p_action
   if(p.p_action==='closed'){record.seconds=p.p_seconds;record.final=p.p_seconds!==undefined}
   return true
  }
  assert.fail(name)
 }
 const supervisor=createCallSupervisor({rpc,key:'synthetic',id:controller,kind:'supervisor',hostGroup:'host-a',closeMs:10,deadlineClock,
  attach:async id=>{attached++;const peer=channel(id,{confirm});peers.push(peer);return peer},
  fetcher:async()=>{assert.equal(record.state,'starting');paid++;return Response.json({session:{id:'live_synthetic'},transport:{type:'webrtc',sdp:'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'}},{status:201})}})
 const request={grant:{owner,sessionID:session,consentID:consent},talkID:talk,payload:{session:{model:'gpt-live-1',store:false}},clientLease:true}
 return {supervisor,rpc,request,peers,get record(){return record},get paid(){return paid},get attached(){return attached},revoke(){authority=false},orphan(){record.claim='77777777-7777-4777-8777-777777777777';record.state='closing';orphan={...record}}}
}
test('call starts durably, arms before delivery, closes on revoked authority and never recreates',async()=>{
 const f=callFixture();const answer=await f.supervisor.setup(f.request)
 assert.equal(answer.supervised,true);assert.equal(f.attached,1);assert.equal(f.record.state,'open')
 await assert.rejects(f.supervisor.setup(f.request));assert.equal(f.paid,1)
 f.revoke();await f.supervisor.tick();assert.equal(f.record.state,'closed');assert.equal(f.record.seconds,12);assert.equal(f.record.final,true)
})
test('arming failure closes its known provider session before returning failure',async()=>{
 const f=callFixture({armFails:true});await assert.rejects(f.supervisor.setup(f.request));assert.equal(f.record.state,'closed');assert.equal(f.paid,1)
})
test('missing final close acknowledgment remains unknown, never falsely final',async()=>{
 const f=callFixture({confirm:false});await f.supervisor.setup(f.request);await f.supervisor.shutdown()
 assert.equal(f.record.state,'unknown');assert.notEqual(f.record.final,true)
})
test('independent watchdog adopts only the existing provider call for closure',async()=>{
 const f=callFixture();await f.supervisor.setup(f.request);f.orphan()
 const watchdog=createCallSupervisor({rpc:f.rpc,key:'synthetic',id:'88888888-8888-4888-8888-888888888888',kind:'watchdog',hostGroup:'host-b',closeMs:10,
  attach:async id=>channel(id),fetcher:async()=>assert.fail('Watchdog recreated paid call')})
 await watchdog.tick();assert.equal(f.record.state,'closed');assert.equal(f.paid,1)
 await f.supervisor.shutdown()
})

test('sideband strips reflected content and detects a blackholed control channel',async()=>{
 const {EventEmitter}=await import('node:events')
 const {attachSideband}=await import('./service-sideband.mjs')
 class FakeSocket extends EventEmitter {
  readyState=1; pings=0
  constructor(){super();queueMicrotask(()=>this.emit('open'))}
  ping(){this.pings++}
  terminate(){this.readyState=3;this.emit('close')}
  send(_bytes,callback){callback()}
 }
 let socket
 const channel=await attachSideband('live_private','synthetic',{dial:()=>socket=new FakeSocket(),pingMs:5,pongMs:5})
 const events=[]
 const drain=(async()=>{for await(const event of channel.events)events.push(event)})()
 socket.emit('message',Buffer.from(JSON.stringify({type:'session.input_audio.append',audio:'PRIVATE_SENTINEL'})))
 socket.emit('message',Buffer.from(JSON.stringify({type:'session.input_transcript.delta',delta:'PRIVATE_SENTINEL'})))
 socket.emit('message',Buffer.from(JSON.stringify({type:'session.usage.updated',usage:{seconds:4},private:'PRIVATE_SENTINEL'})))
 await drain
 assert.ok(socket.pings>=1);assert.deepEqual(events,[{type:'session.usage.updated',sessionID:'live_private',seconds:4}])
 assert.ok(!JSON.stringify(events).includes('PRIVATE_SENTINEL'));channel.dispose()
})

test('temporary result-save failure retries the same answer without another provider call',async()=>{
 const f=workFixture({precommitFailures:1});f.release()
 assert.equal((await runWork({...f,key:'synthetic',persistPause:async()=>{}})).state,'complete')
 assert.equal(f.paid,1);assert.deepEqual(f.finish,['complete','complete'])
})
test('terminal closure metadata survives precommit failure and lost commit acknowledgment',async()=>{
 for(const options of [{terminalFailures:1},{loseTerminalAck:true}]){
  const f=callFixture(options);await f.supervisor.setup(f.request)
  f.peers[0].push({type:'session.closed',sessionID:'live_synthetic',seconds:12})
  await new Promise(r=>setImmediate(r))
  assert.equal(f.supervisor.activeCount,1)
  if(options.terminalFailures)assert.notEqual(f.record.state,'closed')
  await f.supervisor.tick()
  assert.equal(f.record.state,'closed');assert.equal(f.record.seconds,12);assert.equal(f.supervisor.activeCount,0);assert.equal(f.paid,1)
 }
})

test('failed initial provider association retains the known close receipt',async()=>{
 const f=callFixture({providerFailures:1});await assert.rejects(f.supervisor.setup(f.request))
 assert.equal(f.record.provider_id,'live_synthetic');assert.equal(f.record.state,'closed');assert.equal(f.record.final,true);assert.equal(f.paid,1)
})
test('graceful shutdown waits past close timeout for retained terminal persistence',async()=>{
 const f=callFixture({terminalFailures:2});await f.supervisor.setup(f.request)
 let stopped=false;const stop=f.supervisor.shutdown().then(()=>stopped=true)
 await new Promise(r=>setTimeout(r,30));assert.equal(stopped,false);assert.equal(f.supervisor.activeCount,1)
 await stop;assert.equal(f.record.state,'closed');assert.equal(f.record.final,true);assert.equal(f.supervisor.activeCount,0)
})

test('reserved allowance deadline closes the original provider without waiting for another client pulse',async()=>{
 let fire,delay,cleared=false
 const deadlineClock={now:()=>0,setTimeout:(f,ms)=>{fire=f;delay=ms;return 'budget'},clearTimeout:h=>{if(h==='budget')cleared=true}}
 const f=callFixture({voiceDeadline:new Date(600000).toISOString(),deadlineClock})
 await f.supervisor.setup(f.request);assert.equal(delay,600000);assert.equal(f.paid,1)
 fire();await new Promise(r=>setImmediate(r))
 assert.equal(f.record.state,'closed');assert.equal(f.paid,1);assert.equal(cleared,true)
})

test('missing allowance schema cannot silently start an unlimited provider call',async()=>{
 const f=callFixture();const rpc=async(name,p)=>{const result=await f.rpc(name,p);if(name==='begin_journal_call'){delete result.voice_reservation;delete result.voice_deadline}return result}
 const supervisor=createCallSupervisor({rpc,key:'synthetic',kind:'supervisor',hostGroup:'a',fetcher:()=>assert.fail('Paid call without allowance'),attach:()=>assert.fail('Attach without allowance')})
 await assert.rejects(supervisor.setup(f.request));assert.equal(f.record.state,'rejected');assert.equal(f.paid,0)
})
