import test from 'node:test'
import assert from 'node:assert/strict'
import {voiceDateContext} from './voice-date-context.mjs'
import {dateContextSync} from './date-context-sync.mjs'
const flush=()=>new Promise(r=>setImmediate(r))
test('clock changes across midnight and DST without a call deadline or forced restart',()=>{
 for(const [start,end,delay] of [['2026-12-06T04:59:30Z','2026-12-06T05:00:00Z',30000],['2026-03-08T05:00:00Z','2026-03-09T04:00:00Z',23*3600000],['2026-11-01T04:00:00Z','2026-11-02T05:00:00Z',25*3600000]]){
  let now=Date.parse(start);const clock=voiceDateContext('America/New_York',{now:()=>now}),before=clock.snapshot()
  assert.equal(before.delay,delay);now=Date.parse(end);const after=clock.snapshot()
  assert.notEqual(before.key,after.key);assert.ok(after.context.includes(after.key))
  assert.ok(!after.context.includes('restart'))
 }
})
test('updates both model contexts once; only matching acknowledgements release the barrier',async()=>{
 let now=Date.parse('2026-12-06T04:59:59Z');const source={...voiceDateContext('America/New_York',{now:()=>now}),instructions:context=>'Backend rules\n'+context}
 const sent=[];const sync=dateContextSync({source,send:async e=>sent.push(e),authorize:async()=>true})
 try{
  now+=1000;const pending=sync.refresh();const duplicate=sync.refresh();await flush()
  assert.equal(sent.length,2);assert.deepEqual(sent.map(e=>e.type),['session.update','session.instructions.append'])
  assert.equal(sent[1].delegation_id,null);assert.ok(sent[0].session.delegation.responses.instructions.includes('2026-12-06'))
  assert.equal(sync.snapshot().ready,false)
  sync.receive({type:'session.updated',client_event_id:'unrelated'});assert.equal(sync.snapshot().ready,false)
  sync.receive({type:'session.updated',client_event_id:sent[0].event_id});assert.equal(sync.snapshot().ready,false)
  sync.receive({type:'session.instructions.appended',client_event_id:sent[1].event_id})
  assert.equal(await pending,true);assert.equal(await duplicate,true);assert.equal(sync.snapshot().ready,true)
  assert.equal(await sync.refresh(),true);assert.equal(sent.length,2)
  sync.receive({type:'error',error:{client_event_id:sent[0].event_id,code:'responses_validation_failed'}})
  assert.equal(sync.snapshot().ready,false)
 }finally{sync.stop()}
})
test('missing acknowledgement, failed authorization and cancellation keep the call open and context untrusted',async()=>{
 for(const mode of ['timeout','denied','cancel']){
  let now=Date.parse('2026-12-06T04:59:59Z');const source={...voiceDateContext('America/New_York',{now:()=>now}),instructions:x=>x},sent=[]
  const sync=dateContextSync({source,send:async e=>sent.push(e),authorize:async()=>mode!=='denied',timeoutMs:5})
  now+=1000;const pending=sync.refresh();if(mode==='cancel')sync.stop()
  assert.equal(await pending,false);assert.equal(sync.snapshot().ready,false)
  assert.ok(sent.every(e=>e.type!=='session.close'));if(mode==='denied')assert.equal(sent.length,0)
  sync.stop()
 }
})

test('quiet rollover refreshes both contexts without generating a response or closing audio',async()=>{
 let now=Date.parse('2026-12-06T04:59:59Z');const clock=voiceDateContext('America/New_York',{now:()=>now})
 const source={snapshot:()=>({...clock.snapshot(),delay:5}),instructions:x=>x},sent=[]
 let sync;sync=dateContextSync({source,authorize:async()=>true,send:async e=>{
  sent.push(e);queueMicrotask(()=>sync.receive({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id}))
 }})
 try{sync.start();now+=1000;await new Promise(r=>setTimeout(r,15));assert.equal(sync.snapshot().ready,true);assert.equal(sent.length,2);assert.ok(sent.every(e=>!['response.create','session.close'].includes(e.type)))}finally{sync.stop()}
})

test('refresh timeout bounds hung authorization and send callbacks; late resolution cannot emit new commands',async()=>{
 for(const phase of ['authorize','send']){
  let now=Date.parse('2026-12-06T04:59:59Z'),release
  const gate=new Promise(resolve=>release=resolve),source={...voiceDateContext('America/New_York',{now:()=>now}),instructions:x=>x},sent=[]
  const sync=dateContextSync({source,timeoutMs:5,authorize:()=>phase==='authorize'?gate:Promise.resolve(true),send:async e=>{sent.push(e);if(phase==='send')await gate}})
  try{
   now+=1000
   const result=await Promise.race([sync.refresh(),new Promise(resolve=>setTimeout(()=>resolve('not bounded'),30))])
   assert.equal(result,false);assert.equal(sent.length,phase==='send'?1:0)
   release(true);await flush();assert.equal(sent.length,phase==='send'?1:0);assert.equal(sync.snapshot().ready,false)
  }finally{sync.stop()}
 }
})

test('midnight between initial refresh and timer scheduling cannot defer the update for a whole day',async()=>{
 let calls=0;const sent=[]
 const source={initialKey:'2026-12-05',snapshot:()=>({key:++calls===1?'2026-12-05':'2026-12-06',delay:10000,context:'Trusted synthetic date',timeZone:'UTC'}),instructions:x=>x}
 let sync;sync=dateContextSync({source,authorize:async()=>true,send:async e=>{sent.push(e);queueMicrotask(()=>sync.receive({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id}))}})
 try{sync.start();await new Promise(r=>setTimeout(r,15));assert.equal(sent.length,2);assert.equal(sync.snapshot().ready,true)}finally{sync.stop()}
})
