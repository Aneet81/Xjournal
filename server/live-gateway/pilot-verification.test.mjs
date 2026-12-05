import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {pilotVerification,dayFingerprint,journalFingerprint,journalWords,wordsFingerprint} from './pilot-verification.mjs'
import {responsesPilotSelector} from './responses-pilot.mjs'
const fixture=JSON.parse(readFileSync(new URL('./tests/responses-pilot-fixture.json',import.meta.url)))
const fields=fixture.records.slice(0,2).map(record=>({...record.fields,dayKey:record.date}))
const config={records:fields.map((value,index)=>({case:['A','B'][index],date:value.dayKey,fieldsSHA256:dayFingerprint(value),journalSHA256:journalFingerprint(value),journalWordCount:journalWords(value.journal).length,journalWordsSHA256:wordsFingerprint(journalWords(value.journal))}))}
const identity={binding:{providerID:'live_fixture',talkID:fixture.talkID},responseID:'resp_fixture',delegationID:'item_fixture',callID:'call_fixture',tool:'get_day'}
test('verification maps exact model dates and serialized records to fixture aliases without content in diagnostics',()=>{
 const observations=[],verify=pilotVerification(config,e=>observations.push(e)).verifyTool
 for(const value of fields)verify({...identity,arguments:{date:value.dayKey},serialized:JSON.stringify({status:'found',fields:value})})
 assert.deepEqual(observations.map(e=>[e.requestedCase,e.returnedCase,e.dateMatchesResult,e.fieldsMatch,e.journalMatch]),[['A','A',true,true,true],['B','B',true,true,true]])
 for(const event of observations)assert.equal(event.callID,identity.callID)
 const trace=JSON.stringify(observations)
 for(const value of fields){assert.ok(!trace.includes(value.dayKey));assert.ok(!trace.includes(value.journal))}
 assert.ok(!trace.includes('SHA256'))
})
test('verification distinguishes wrong date, changed journal, missing result and unplanned conversation',()=>{
 const observations=[],verify=pilotVerification(config,e=>observations.push(e)).verifyTool
 const emit=(date,result)=>verify({...identity,arguments:{date},serialized:JSON.stringify(result)})
 emit(fields[0].dayKey,{status:'found',fields:fields[1]})
 emit(fields[0].dayKey,{status:'found',fields:{...fields[0],journal:'PRIVATE_CHANGED_SENTINEL'}})
 emit(fields[0].dayKey,{status:'not_found'})
 emit('1999-01-01',{status:'not_found'})
 assert.deepEqual(observations.map(e=>[e.dateMatchesResult,e.fieldsMatch,e.journalMatch]),[[false,false,false],[true,false,false],[null,null,null],[null,null,null]])
 assert.equal(observations[3].requestedCase,'unplanned')
 assert.ok(!JSON.stringify(observations).includes('PRIVATE_CHANGED_SENTINEL'))
})
test('verification is absent by default and rejects malformed expectations',()=>{
 assert.equal(pilotVerification(undefined,()=>{}),undefined)
 for(const bad of [null,{}, {records:[]},{records:[config.records[0],config.records[0]]},
  {records:[{...config.records[0],date:'2000-02-30'},config.records[1]]},
  {records:[{...config.records[0],fieldsSHA256:'PRIVATE_TOKEN'},config.records[1]]}])assert.throws(()=>pilotVerification(bad,()=>{}))
})
test('trusted verification wiring never supplies expectations to the models',()=>{
 const id='11111111-1111-4111-8111-111111111111',clock=()=>Date.parse('2026-12-03T17:00:00Z')
 const selection={owner:id,sessionID:id,talkID:id,timeZone:'America/New_York',expiresAt:'2026-12-03T17:10:00Z'}
 const input={grant:{owner:id,sessionID:id},talkID:id,pilot:{id,version:1,timeZone:selection.timeZone}}
 const select=verification=>responsesPilotSelector(JSON.stringify({...selection,verification}),{rpc:()=>{},now:clock})(input)
 const payload={session:{model:'gpt-live-1',instructions:'Existing opening',audio:{output:{voice:'meridian'}}}}
 assert.deepEqual(select(config).configure(payload),select(undefined).configure(payload))
 assert.equal(typeof select(config).backend.attachOptions({},()=>true).responses.verifyTool,'function')
 assert.equal(select(undefined).backend.attachOptions({},()=>true).responses.verifyTool,undefined)
})

test('continuation quote verification separates faithful wording from summaries without logging text',()=>{
 const observations=[],verify=pilotVerification(config,e=>observations.push(e)).verifyResponse
 const emit=text=>verify({...identity,response:{output:[{type:'message',role:'assistant',content:[{type:'output_text',text}]}]}})
 emit('On the selected date: "'+fields[0].journal+'"')
 emit(fields[1].journal)
 emit('You planted flowers. PRIVATE_TEXT_SENTINEL')
 verify({...identity,response:{output:[{type:'function_call',name:'get_day'}]}})
 assert.deepEqual(observations.map(e=>[e.quoteMatchesA,e.quoteMatchesB,e.hasAssistantText]),[[true,false,true],[false,true,true],[false,false,true],[false,false,false]])
 for(const value of fields)assert.ok(!JSON.stringify(observations).includes(value.journal))
 assert.ok(!JSON.stringify(observations).includes('PRIVATE_TEXT_SENTINEL'))
})
