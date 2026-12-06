import test from 'node:test'
import assert from 'node:assert/strict'
import {DAY_FIELDS} from './get-day.mjs'
import {A,B,simulation,until} from './tests/responses-simulation.mjs'

test('free HTTP/sideband workflow: normal setup, two saved dates, account isolation, missing day and End',{timeout:15000},async t=>{
 const f=await simulation(t),call=await f.setup()
 assert.equal(call.status,201);assert.deepEqual(call.answer.responses,{version:1,type:'responses'})
 assert.equal(f.providerCalls,1);assert.equal(f.reservations,1)
 const config=f.payloads[0].session
 assert.equal(config.delegation.type,'responses');assert.deepEqual(config.delegation.responses.tools.map(t=>t.name),['get_day'])
 assert.equal(config.delegation.responses.max_output_tokens,32768);assert.equal(config.audio.output.voice,'meridian')
 assert.ok(JSON.stringify(config.input).includes('Synthetic current-day opening context.'))
 const first=await f.lookup(call,'2000-02-29',1),correction=await f.lookup(call,'2000-02-28',2)
 assert.equal(first.fields.journal,'Synthetic tulip entry.');assert.equal(correction.fields.journal,'Synthetic paper cranes entry.')
 assert.deepEqual(Object.keys(first.fields).sort(),[...DAY_FIELDS].sort());assert.equal(correction.date,'2000-02-28')
 assert.equal((await f.lookup(call,'2000-02-27',3)).status,'not_found','Another synthetic account owns this day')
 assert.equal((await f.lookup(call,'2000-01-01',4)).status,'not_found')
 assert.ok(f.reads.every(r=>r.p_owner===A.owner&&r.p_session===A.sessionID&&r.p_consent===A.consentID))
 await f.end(call);assert.equal(f.calls.get(call.talkID).seconds,3)
 const other=await f.setup(B);assert.equal(other.status,201)
 assert.equal((await f.lookup(other,'2000-02-27',1)).fields.journal,'Other synthetic account only.')
 assert.equal((await f.lookup(other,'2000-02-29',2)).status,'not_found')
 await f.end(other);assert.equal(f.providerCalls,2)
})

for(const mode of ['disabled','old-app','server-unavailable','revoked-before-start'])test('free setup refusal: '+mode,{timeout:15000},async t=>{
 const f=await simulation(t,{enabled:mode!=='disabled'})
 if(mode==='server-unavailable')await f.stop()
 if(mode==='revoked-before-start')f.revoke()
 const result=await f.setup(A,{capable:mode!=='old-app'})
 assert.equal(result.status,mode==='old-app'?426:mode==='revoked-before-start'?401:mode==='server-unavailable'?502:503)
 assert.equal(f.providerCalls,0);assert.equal(f.reservations,0);assert.equal(f.setupClaims,0)
})

for(const mode of ['End','consent revocation'])test('free '+mode+' during delayed read suppresses late tool results and continuation',{timeout:15000},async t=>{
 const f=await simulation(t),call=await f.setup(),release=f.hold()
 const d='delegation_cancel',r='response_cancel',event=inner=>({type:'response.event',delegation_id:d,event:inner})
 f.emit(call,{type:'session.delegation.created',delegation:{id:d,target:'responses',response_id:r}})
 f.emit(call,event({type:'response.created',response:{id:r}}))
 f.emit(call,event({type:'response.output_item.done',item:{type:'function_call',call_id:'cancelled_call',name:'get_day',arguments:'{"date":"2000-02-29"}'}}))
 f.emit(call,event({type:'response.completed',response:{id:r,output:[]}}))
 await until(()=>f.readStarted)
 if(mode==='End')await f.end(call);else await f.revokeAndClose(call)
 release();await new Promise(r=>setTimeout(r,30))
 assert.ok(!f.sent.some(e=>e.type==='response.create'||e.item?.type==='function_call_output'))
})
