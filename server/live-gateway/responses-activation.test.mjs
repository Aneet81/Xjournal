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
  assert.equal(result.session.delegation.responses.max_output_tokens,32768)
  assert.deepEqual(result.session.delegation.responses.reasoning,{effort:'low'})
  assert.equal(selected.backend.attachOptions({},()=>true).responses.maxResponses,512)
  assert.deepEqual(result.session.delegation.responses.tools.map(t=>t.name),['get_day'])
  assert.deepEqual(result.session.audio,original.session.audio);assert.deepEqual(result.session.input,original.session.input)
  assert.deepEqual(selected.acknowledgement,{version:1,type:'responses'})
  assert.equal(selected.deadline,Infinity) // Existing reservation remains the only normal call deadline.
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

test('backend admission date is fixed without rewriting the existing phone capture context',()=>{
 const selected=responsesActivation({enabled:true,rpc:()=>{},now:()=>Date.parse('2026-12-06T05:00:01Z')})(request)
 const input=[{role:'developer',content:[{type:'input_text',text:'Synthetic phone capture day 2026-12-05'}]}]
 const result=selected.configure({session:{instructions:'Existing opening',input}})
 assert.deepEqual(result.session.input,input)
 for(const instructions of [result.session.instructions,result.session.delegation.responses.instructions]){
  assert.ok(instructions.includes('2026-12-06'));assert.ok(instructions.includes('fixed reference for this entire call'))
 }
})
