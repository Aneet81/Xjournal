// Free synthetic fault probes. These characterize current behavior; no provider/network calls.
import test from 'node:test'
import assert from 'node:assert/strict'
import {createCallSupervisor} from './call-supervisor.mjs'
const flush=()=>new Promise(r=>setImmediate(r))
const deferred=()=>{let resolve;const promise=new Promise(r=>resolve=r);return {promise,resolve}}
function fixture({slowClosing,slowSend,failClosing=false,confirm=true}={}) {
 let fire,created=0,closed=0,sent=0,orphan=null,now=0
 const row={user_id:'synthetic-owner',talk_id:'synthetic-talk',session_id:'synthetic-session',consent_id:'synthetic-consent',claim:'synthetic-claim',setup_claim:'synthetic-setup',voice_reservation:'synthetic-reservation',voice_deadline:new Date(600000).toISOString(),state:'starting'}
 const peers=[]
 const rpc=async(name,p)=>{
  if(name==='begin_journal_call')return {...row}
  if(name==='touch_journal_service')return null
  if(name==='claim_orphan_journal_call'){const result=orphan;orphan=null;return result}
  if(name==='journal_call_state')return {state:row.state,valid:true}
  if(name==='record_journal_call_terminal'){row.state='closed';row.seconds=p.p_seconds;closed++;return true}
  if(name==='update_journal_call'){
   if(p.p_action==='closing'){if(slowClosing)await slowClosing.promise;if(failClosing)throw Error('Synthetic database outage')}
   if(p.p_action==='provider')row.provider_id=p.p_provider
   if(['open','closing','unknown'].includes(p.p_action))row.state=p.p_action
   return true
  }
  assert.fail(name)
 }
 const attach=async()=>{
  const events=[],waiters=[];let ended=false
  const push=e=>{events.push(e);waiters.shift()?.()}
  const peer={push,events:{async *[Symbol.asyncIterator](){while(!ended||events.length){if(events.length)yield events.shift();else await new Promise(r=>waiters.push(r))}}},
   async closeSession(){sent++;if(slowSend)await slowSend.promise;if(confirm)push({type:'session.closed',sessionID:row.provider_id,seconds:634})},
   dispose(){ended=true;waiters.shift()?.()}}
  peers.push(peer);return peer
 }
 const clock={now:()=>now,setTimeout:(f,delay)=>{fire=f;assert.equal(delay,600000-now);return 1},clearTimeout(){}}
 const supervisor=createCallSupervisor({rpc,key:'synthetic',attach,closeMs:10,deadlineClock:clock,fetcher:async()=>{created++;return Response.json({session:{id:'live_synthetic'},transport:{type:'webrtc',sdp:'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'}},{status:201})}})
 return {row,peers,rpc,attach,supervisor,get sent(){return sent},get closed(){return closed},get created(){return created},
  start:()=>supervisor.setup({grant:{owner:row.user_id,sessionID:row.session_id,consentID:row.consent_id},talkID:row.talk_id,payload:{session:{store:false}}}),
  deadline(){now=600000;fire()},orphan(){orphan={...row}},}
}
test('deadline requests closure but preserves provider634 rather than inventing600',async()=>{
 const f=fixture();await f.start();f.deadline();await flush();assert.equal(f.sent,1);assert.equal(f.closed,1);assert.equal(f.row.seconds,634);assert.equal(f.created,1)
})
test('slow closing database response delays provider close: confirmed current gap',async()=>{
 const gate=deferred(),f=fixture({slowClosing:gate});await f.start();f.deadline();await flush();assert.equal(f.sent,0)
 gate.resolve();await flush();assert.equal(f.closed,1)
})
test('rejected closing database write still attempts provider close',async()=>{
 const f=fixture({failClosing:true});await f.start();f.deadline();await flush();assert.equal(f.sent,1);assert.equal(f.closed,1)
})
test('slow send is outside close acknowledgement timeout: confirmed current gap',async()=>{
 const gate=deferred(),f=fixture({slowSend:gate});await f.start();f.deadline();await flush()
 assert.equal(f.sent,1);assert.equal(f.closed,0);assert.equal(f.supervisor.activeCount,1)
 // The configured10ms acknowledgement wait has not bounded this pending send.
 await new Promise(r=>setTimeout(r,30));assert.equal(f.supervisor.activeCount,1)
 gate.resolve();await flush();assert.equal(f.closed,1)
})
test('late terminal after timeout remains unconfirmed and watchdog retries original provider',async()=>{
 const f=fixture({confirm:false});await f.start();f.deadline();await new Promise(r=>setTimeout(r,30));assert.equal(f.row.state,'unknown');assert.equal(f.closed,0)
 f.orphan()
 const watchdog=createCallSupervisor({rpc:f.rpc,key:'synthetic',kind:'watchdog',hostGroup:'independent',attach:async()=>{const peer=await f.attach();const close=peer.closeSession;peer.closeSession=async()=>{await close();peer.push({type:'session.closed',sessionID:f.row.provider_id,seconds:634})};return peer},closeMs:10,fetcher:()=>assert.fail('Watchdog must not create a paid session')})
 await watchdog.tick();assert.equal(f.closed,1);assert.equal(f.created,1);await watchdog.shutdown()
})
test('primary failure leaves existing provider for watchdog closure, without recreation',async()=>{
 const f=fixture();await f.start();f.orphan()
 const watchdog=createCallSupervisor({rpc:f.rpc,key:'synthetic',kind:'watchdog',hostGroup:'independent',attach:f.attach,closeMs:10,fetcher:()=>assert.fail('No paid setup')})
 await watchdog.tick();assert.equal(f.closed,1);assert.equal(f.created,1);await f.supervisor.shutdown();await watchdog.shutdown()
})
test('delayed terminal within acknowledgement wait is retained as final provider usage',async()=>{
 const f=fixture({confirm:false});await f.start();const closing=f.supervisor.closeTalk(f.row.user_id,f.row.talk_id)
 await flush();assert.equal(f.closed,0)
 f.peers[0].push({type:'session.closed',sessionID:f.row.provider_id,seconds:634})
 assert.equal(await closing,true);assert.equal(f.closed,1);assert.equal(f.row.seconds,634)
})
