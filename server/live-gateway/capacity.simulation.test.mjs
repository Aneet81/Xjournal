import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {monitorEventLoopDelay, performance} from 'node:perf_hooks'
import test from 'node:test'
import {simulation, until} from './tests/responses-simulation.mjs'

// Fixed offered rates, no automatic retries. The signed-in population is
// represented by distinct synthetic identities, not 1,000 permanent sockets.
const cases = [
 {users: 25, calls: 4, rate: 10, seconds: 5},
 {users: 100, calls: 8, rate: 25, seconds: 8},
 {users: 1000, calls: 16, rate: 50, seconds: 20},
 {users: 1000, calls: 16, rate: 50, seconds: 20, delayRead: 150},
]
const enabled = process.env.JOURNAL_CAPACITY_SIMULATION === '1'
const pause = ms => new Promise(resolve => setTimeout(resolve, ms))

function p95(values) {
 const sorted = [...values].sort((a,b) => a-b)
 return Math.round(sorted[Math.ceil(sorted.length * .95) - 1])
}

for (const profile of cases) {
 test('local capacity '+JSON.stringify(profile), {skip: !enabled, timeout: 60000}, async t => {
  const accounts = Array.from({length: profile.users}, (_,i) => ({
   owner: randomUUID(), sessionID: randomUUID(), consentID: randomUUID(), marker: 'Synthetic owner '+i,
  }))
  const f = await simulation(t, {accounts, delayRead: profile.delayRead, background:true})
  const loop = monitorEventLoopDelay({resolution: 20})
  loop.enable()
  t.after(() => loop.disable())
  const cpu = process.cpuUsage()
  const start = performance.now()
  let rss = process.memoryUsage.rss()
  const sample = setInterval(() => { rss = Math.max(rss, process.memoryUsage.rss()) }, 100)
  t.after(() => clearInterval(sample))
  const measure = async (list, fn) => {
   const from = performance.now()
   const result = await fn()
   list.push(performance.now() - from)
   return result
  }
  const setupTimes = [], authTimes = [], readTimes = [], closeTimes = [], refusalTimes = []
  const calls = await Promise.all(accounts.slice(0, profile.calls).map(account => measure(setupTimes, () => f.setup(account))))
  assert.deepEqual(calls.map(call => call.status), Array(profile.calls).fill(201), 'Initial setup statuses')
  assert.ok(f.payloads.every(payload => payload.session.delegation.responses.tools.map(tool => tool.name).join() === 'get_day'))

  if (profile.calls === 16) {
   const overflow = await Promise.all(accounts.slice(16, 48).map(account => measure(refusalTimes, () => f.setup(account))))
   assert.ok(overflow.every(call => call.status === 502))
   assert.equal(f.providerCalls, 16)
   assert.equal(f.reservations, 16)
  }

  const runStart = performance.now()
  const requests = new Set(), checks = []
  const load = (async () => {
   for (let i = 0; i < profile.rate * profile.seconds; i++) {
    await pause(Math.max(0, runStart + i * 1000 / profile.rate - performance.now()))
    assert.ok(requests.size < 100, 'Load generator reached its in-flight safety bound')
    const pending = measure(authTimes, async () => {
     const response = await f.request(accounts[i % accounts.length], {action:'capabilities'})
     return (await response.json()).allowNew === true && response.status === 200
    }).then(ok => checks.push(ok), () => checks.push(false))
    requests.add(pending)
    void pending.then(() => requests.delete(pending))
   }
   await Promise.all(requests)
  })()
  const lookups = (async () => {
   for (let i = 1; i <= Math.floor(profile.seconds / 2); i++) {
    const results = await Promise.all(calls.map(call => measure(readTimes, () => f.lookup(call,'2000-02-29',i))))
    assert.deepEqual(results.map(result => result.fields?.journal), calls.map(call => call.account.marker))
    await f.tick()
    await pause(Math.max(0, runStart + i * 2000 - performance.now()))
   }
  })()
  const settled = await Promise.allSettled([load, lookups])
  for (const result of settled) if (result.status === 'rejected') throw result.reason
  const sustainedSeconds = (performance.now() - runStart) / 1000
  assert.equal(checks.length, profile.rate * profile.seconds)
  assert.ok(checks.every(Boolean))
  const invalid = await f.request({owner:randomUUID()}, {action:'capabilities'})
  assert.equal(invalid.status,401)
  const foreign = await f.request(accounts.at(-1), {action:'pulse',talkID:calls[0].talkID,close:true})
  assert.equal(foreign.status,503)
  assert.equal(f.calls.get(calls[0].talkID).state,'open')

  const disconnected = calls.pop()
  f.peers.get(disconnected.answer.session.id).terminate()
  await until(() => f.calls.get(disconnected.talkID).final)
  const closures = calls.map(call => measure(closeTimes, async () => {
   const response = await f.request(call.account,{action:'pulse',talkID:call.talkID,close:true})
   assert.equal(response.status,200)
   await until(() => f.calls.get(call.talkID).final)
  }))
  await until(() => calls.every(call=>f.calls.get(call.talkID).state==='closing'))
  await f.tick()
  await Promise.all(closures)
  const replacement = await f.setup(accounts.at(-1))
  assert.equal(replacement.status,201)
  await f.stop() // Graceful shutdown while a call is open.
  await until(() => f.peers.size === 0)
  assert.ok([...f.calls.values()].every(call => call.final && call.state === 'closed'))
  assert.equal(f.activeCount,0)
  const providerCalls=f.providerCalls
  assert.equal((await f.setup(accounts[0])).status,502)
  assert.equal(f.providerCalls,providerCalls)

  const elapsed = performance.now() - start
  const used = process.cpuUsage(cpu)
  const result = {profile, requests:checks.length, lookupCount:readTimes.length,
   requestsPerSecond: +(checks.length / sustainedSeconds).toFixed(1),
   p95Ms: {setup:p95(setupTimes), auth:p95(authTimes), getDay:p95(readTimes), close:p95(closeTimes),
    ...(refusalTimes.length ? {overflow:p95(refusalTimes)} : {})},
   cpuPercent: Math.round((used.user + used.system) / elapsed / 10),
   peakRssMiB: Math.round(rss / 2**20), loopP95Ms: Math.round(loop.percentile(95) / 1e6),
   traffic:f.traffic, activeAfter:f.activeCount, socketsAfter:f.peers.size,
  }
  t.diagnostic(JSON.stringify(result))
  assert.ok(result.p95Ms.setup <= 2000 && result.p95Ms.auth <= 500 && result.p95Ms.getDay <= 1000)
  assert.ok(result.p95Ms.close <= 2000 && (result.p95Ms.overflow ?? 0) <= 2000)
  assert.ok(result.requestsPerSecond >= profile.rate * .95)
  assert.ok(result.loopP95Ms <= 100 && result.peakRssMiB <= 384)
 })
}

test('a starting call keeps one slot even if its sideband closes early',{skip:!enabled,timeout:10000}, async t=>{
 const accounts=Array.from({length:18},()=>({owner:randomUUID(),sessionID:randomUUID(),consentID:randomUUID()}))
 const f=await simulation(t,{accounts})
 const release=f.holdOpen()
 try {
  const first=f.setup(accounts[0],{talkID:'ABCDEF04-4444-4444-8444-000000000001'})
  await until(()=>f.openWaiting===1)
  const next=accounts.slice(1,16).map(account=>f.setup(account))
  await until(()=>f.openWaiting===16)
  assert.equal((await f.setup(accounts[16])).status,502)
  f.peers.get('live_sim_1').terminate()
  await until(()=>f.activeCount===15)
  assert.equal((await f.setup(accounts[17])).status,502)
  assert.equal(f.reservations,16)
  release()
  assert.equal((await first).status,502)
  assert.ok((await Promise.all(next)).every(call=>call.status===201))
 } finally {
  release()
 }
})
