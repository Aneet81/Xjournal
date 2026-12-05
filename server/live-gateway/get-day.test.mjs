import test from 'node:test'
import assert from 'node:assert/strict'
import {createGetDayTool,createGetDayResponsesBackend,validJournalDate,DAY_FIELDS} from './get-day.mjs'

const binding={owner:'owner',talkID:'talk',claim:'claim',sessionID:'session',consentID:'consent',providerID:'provider'}
const context=()=>({binding,signal:new AbortController().signal})
const row=()=>({status:'found',fields:Object.fromEntries(DAY_FIELDS.map(key=>[key,key==='dayKey'?'2026-12-02':key.startsWith('rating')?null:''])),revision:'9007199254740993',cloudUpdatedAt:'2026-12-03T00:00:00Z'})

test('get_day is the only tool and accepts exactly a real ISO calendar date',()=>{
  const tool=createGetDayTool({rpc:async()=>{}})
  for(const date of ['2026-12-02','2000-02-29','0001-01-01','9999-12-31'])assert.equal(tool.validate({date}),true,date)
  for(const date of ['2026-02-29','1900-02-29','2026-04-31','2026-13-01','2026-1-01','0000-01-01','yesterday','2026-12-02\n',null])assert.equal(validJournalDate(date),false,String(date))
  assert.equal(tool.validate({date:'2026-12-02',user_id:'other'}),false)
  const payload=createGetDayResponsesBackend({rpc:async()=>{}}).configure({session:{model:'gpt-live-1',instructions:'Existing opening'}})
  assert.deepEqual(payload.session.delegation.responses.tools.map(t=>t.name),['get_day'])
  assert.equal(payload.session.instructions,'Existing opening')
})

test('saved values, blanks, missing fields and large revision remain distinct',async()=>{
  const value=row();value.fields.journal='Exact saved journal';value.fields.wakeUp='1-2';value.fields.workHours='0';value.fields.learned=null
  const tool=createGetDayTool({rpc:async(name,p,signal)=>{
    assert.equal(name,'read_live_journal_day');assert.deepEqual(p,{p_owner:'owner',p_talk:'talk',p_claim:'claim',p_session:'session',p_consent:'consent',p_provider:'provider',p_date:'2026-12-02'})
    assert.ok(signal instanceof AbortSignal);return value
  }})
  const result=await tool.execute({date:'2026-12-02'},context())
  assert.equal(result.status,'found');assert.equal(result.fields.wakeUp,'1-2');assert.equal(result.fields.workHours,'0')
  assert.ok(!result.blankFields.includes('workHours'));assert.ok(result.blankFields.includes('bedtime'))
  assert.ok(result.missingFields.includes('learned'));assert.equal(result.revision,'9007199254740993')
  assert.equal(result.coverage.phoneFreshness,'unknown')
})

test('missing, denied, failed, oversized, malformed and cancelled reads are never empty records',async()=>{
  for(const status of ['not_found','access_denied','unavailable','too_large']) {
    const result=await createGetDayTool({rpc:async()=>({status})}).execute({date:'2026-12-02'},context())
    assert.equal(result.status,status);assert.equal(result.fields,undefined)
  }
  for(const patch of [{fields:{...row().fields,private:'not allowed'}},{fields:{...row().fields,ratingNumber:Infinity}},{fields:{...row().fields,dayKey:'2026-12-01'}},{revision:7}]) {
    const result=await createGetDayTool({rpc:async()=>({...row(),...patch})}).execute({date:'2026-12-02'},context())
    assert.equal(result.status,'unavailable');assert.equal(result.fields,undefined)
  }
  const large=row();large.fields.journal='語'.repeat(10000)
  assert.equal((await createGetDayTool({rpc:async()=>large}).execute({date:'2026-12-02'},context())).status,'too_large')
  const tool=createGetDayTool({rpc:async()=>{throw Error('PRIVATE_SENTINEL')}})
  assert.equal((await tool.execute({date:'2026-12-02'},context())).status,'unavailable')
  const controller=new AbortController();controller.abort()
  assert.equal((await tool.execute({date:'2026-12-02'},{binding,signal:controller.signal})).status,'cancelled')
})
