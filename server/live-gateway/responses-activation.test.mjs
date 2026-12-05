import test from 'node:test'
import assert from 'node:assert/strict'
import {responsesActivation} from './responses-activation.mjs'
import {createGetDayTool} from './get-day.mjs'
const request={responses:{version:1,timeZone:'America/New_York'}}
test('disabled and older clients never select a fallback',()=>{
 assert.throws(()=>responsesActivation({rpc:()=>{}})(request))
 const select=responsesActivation({enabled:true,rpc:()=>{}})
 for(const input of [{},{pilot:{}},{responses:{version:2,timeZone:'UTC'}},{responses:{version:1,timeZone:'bad/zone'}},{responses:{version:1,timeZone:'UTC',owner:'forged'}}])assert.throws(()=>select(input))
})
test('every authenticated account uses the same one-tool Responses configuration without pilot/cohort selection',()=>{
 const select=responsesActivation({enabled:true,rpc:()=>{},now:()=>Date.parse('2026-12-05T19:00:00Z')})
 for(const owner of ['synthetic-a','synthetic-b']){
  const selected=select({...request,grant:{owner}})
  const original={session:{instructions:'Opening',audio:{output:{voice:'meridian'}},input:[{content:'Existing opening evidence'}]}}
  const result=selected.configure(original)
  assert.equal(result.session.delegation.type,'responses')
  assert.deepEqual(result.session.delegation.responses.tools.map(t=>t.name),['get_day'])
  assert.deepEqual(result.session.audio,original.session.audio);assert.deepEqual(result.session.input,original.session.input)
  assert.deepEqual(selected.acknowledgement,{version:1,type:'responses'})
  assert.equal(selected.deadline,Date.parse('2026-12-06T05:00:00Z')) // Existing reservation remains the only normal call deadline.
 }
})
test('local date expiry suppresses reads and late results without guessing or changing call limits',async()=>{
 let current=true,reads=0
 const tool=createGetDayTool({isDateContextCurrent:()=>current,rpc:async()=>{reads++;current=false;return {status:'not_found'}}})
 const context={signal:new AbortController().signal,binding:{}}
 assert.equal((await tool.execute({date:'2026-12-04'},context)).reason,'date_context_expired')
 assert.equal((await tool.execute({date:'2026-12-04'},context)).reason,'date_context_expired');assert.equal(reads,1)
})

test('session deadline ends at local date rollover, including DST days, even without another tool request',()=>{
 for(const [start,expected] of [
  ['2026-12-06T04:59:30Z','2026-12-06T05:00:00Z'],
  ['2026-03-08T05:00:00Z','2026-03-09T04:00:00Z'],
  ['2026-11-01T04:00:00Z','2026-11-02T05:00:00Z']]){
  const chosen=responsesActivation({enabled:true,rpc:()=>{},now:()=>Date.parse(start)})(request)
  assert.equal(chosen.deadline,Date.parse(expected))
 }
})

test('tool and lifecycle traces retain the same stable content-free component',async()=>{
 const {voiceObserver}=await import('./responses-activation.mjs');const lines=[]
 const observe=voiceObserver(line=>lines.push(JSON.parse(line)))
 observe({stage:'tool_result',status:'found'})
 observe({stage:'call_control',event:'terminal_received'})
 assert.ok(lines.every(line=>line.component==='responses_voice'))
 assert.equal(lines[1].event,'terminal_received')
})
