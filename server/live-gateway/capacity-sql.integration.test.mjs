import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {performance} from 'node:perf_hooks'
import test from 'node:test'
import {simulation} from './tests/responses-simulation.mjs'

const port = Number(process.env.JOURNAL_CAPACITY_SQL_PORT)
const pause = ms => new Promise(resolve => setTimeout(resolve, ms))

function localRPC(t,lostReplies){
 assert.ok(Number.isInteger(port) && port > 1024 && port < 65536)
 return async (name, params) => {
  const response = await fetch('http://127.0.0.1:'+port+'/'+name, {
   method:'POST',headers:{Authorization:process.env.JOURNAL_CAPACITY_SQL_TOKEN},body:JSON.stringify(params),signal:AbortSignal.timeout(5000),redirect:'error',
  })
  const result = await response.json()
  if (!response.ok) {
   t.diagnostic(name+' denied: '+result.error)
   throw Error('Synthetic SQL RPC failed')
  }
  const shouldDrop = name==='record_journal_call_terminal' ||
   (name==='finish_journal_work' && params.p_state==='complete')
  if(shouldDrop && lostReplies && !lostReplies.has(name)){
   lostReplies.add(name)
   throw Error('Simulated lost reply after SQL committed')
  }
  return result
 }
}

test('local PostgreSQL voice and saving mix', {skip: !port, timeout: 80000}, async t => {
 const lostReplies = new Set()
 const sqlRPC=localRPC(t,lostReplies)
 const accounts = Array.from({length:20}, (_,index) => ({
  owner:randomUUID(), sessionID:randomUUID(), consentID:randomUUID(), source:randomUUID(),marker:'Synthetic saved journal '+index,
 }))
 await sqlRPC('seed',accounts)
 const original=await sqlRPC('state',{})
 const f = await simulation(t,{accounts,sqlRPC,background:true})
 const calls = await Promise.all(accounts.slice(0,8).map(account=>f.setup(account)))
 assert.deepEqual(calls.map(call=>call.status), Array(8).fill(201))
 const start = performance.now()
 const jobs = accounts.slice(0,6).map(account=>({account,id:randomUUID(),
  body:{sessionID:account.source,revision:1}}))
 const submit = job => f.request(job.account,{action:'submit',operation:'talkOrganization',id:job.id,body:job.body})
 const poll = (job,account=job.account) => f.request(account,{action:'poll',id:job.id})
 assert.deepEqual((await Promise.all(jobs.map(submit))).map(r=>r.status),Array(6).fill(202))
 assert.equal((await poll(jobs[0],accounts.at(-1))).status,503)
 assert.equal((await submit(jobs[0])).status,202)
 while(f.providerWorkCalls===0){
  assert.ok(performance.now()-start<8000,'The first background job did not start')
  await pause(50)
 }
 const states=await Promise.all(jobs.map(async job=>(await (await poll(job)).json()).state))
 assert.ok(states.includes('dispatching'))
 for(let wave=1;wave<=3;wave++){
  const reads = await Promise.all(calls.map(call=>f.lookup(call,'2000-02-29',wave)))
  assert.deepEqual(reads.map(read=>read.fields?.journal), calls.map(call=>call.account.marker))
  const pulses = await Promise.all(calls.map(call=>f.request(call.account,{action:'pulse',talkID:call.talkID,close:false})))
  assert.ok(pulses.every(pulse=>pulse.status===200))
  await pause(1000)
 }
 const closed = await Promise.all(calls.map(call=>f.request(call.account,{action:'pulse',talkID:call.talkID,close:true})))
 assert.ok(closed.every(close=>close.status===200))
 await f.tick()
 for(const job of jobs){
  for(;;){
   const reply = await poll(job)
   assert.equal(reply.status,200)
   const state = await reply.json()
   if(state.state==='complete'){
    assert.equal(state.result.id,'output_'+job.id)
    break
   }
   assert.ok(performance.now()-start<45000,'Work missed the 45 second queue-to-save target')
   assert.ok(['queued','leased','dispatching'].includes(state.state),JSON.stringify(state))
   await pause(500)
  }
 }
 await f.stop()
 const state = await sqlRPC('state',{})
 t.diagnostic(JSON.stringify(state))
 assert.deepEqual(state,{unfinishedCalls:0,holds:0,jobs:6,checkpoints:20,
  checkpointFingerprint:original.checkpointFingerprint,maxQueueMs:state.maxQueueMs})
 assert.ok(state.maxQueueMs<=45000)
 assert.deepEqual([...lostReplies].sort(),['finish_journal_work','record_journal_call_terminal'])
 assert.equal(f.providerWorkCalls,6,'A lost database reply must not dispatch duplicate work')
 assert.equal(f.peers.size,0)

})

test('local PostgreSQL abrupt primary failure', {skip: !port, timeout: 30000}, async t => {
 const sqlRPC=localRPC(t)
 const accounts=Array.from({length:5},(_,index)=>({
  owner:randomUUID(),sessionID:randomUUID(),consentID:randomUUID(),source:randomUUID(),marker:'Synthetic crash owner '+index,
 }))
 await sqlRPC('seed',accounts)
 const original=await sqlRPC('state',{})
 const crashFixture=await simulation(t,{accounts,sqlRPC,separatePrimary:true,providerPrefix:'live_crash_'})
 const interrupted=await Promise.all(accounts.slice(0,4).map(account=>crashFixture.setup(account)))
 assert.deepEqual(interrupted.map(call=>call.status),Array(4).fill(201))
 await crashFixture.crashPrimary()
 const failed=await crashFixture.setup(accounts.at(-1))
 assert.equal(failed.status,502)
 assert.equal(crashFixture.providerCalls,4)
 const stuck=await sqlRPC('state',{})
 assert.equal(stuck.unfinishedCalls,4)
 assert.equal(stuck.holds,4)
 // Advance the affected rows' lease age explicitly, then use the actual
 // watchdog/SQL orphan claim and terminal settlement, one call per tick.
 await sqlRPC('expire_primary',{})
 for(let i=0;i<4;i++)await crashFixture.tick()
 const recovered=await sqlRPC('state',{})
 assert.equal(recovered.unfinishedCalls,0)
 assert.equal(recovered.holds,0)
 assert.equal(recovered.jobs,original.jobs)
 assert.equal(recovered.checkpoints,original.checkpoints)
 assert.equal(recovered.checkpointFingerprint,original.checkpointFingerprint)
 assert.equal(crashFixture.providerCalls,4)
 await crashFixture.stop()
 t.diagnostic('Abrupt exit retained four holds, then four watchdog claims settled them without new provider sessions')
})
