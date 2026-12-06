import test from 'node:test'
import assert from 'node:assert/strict'
import {responsesPilotSelector} from './responses-pilot.mjs'
const config={owner:'11111111-1111-4111-8111-111111111111',sessionID:'22222222-2222-4222-8222-222222222222',
  talkID:'33333333-3333-4333-8333-333333333333',timeZone:'America/New_York',expiresAt:'2026-12-03T18:00:00Z'}
const input={grant:{owner:config.owner,sessionID:config.sessionID},talkID:config.talkID,pilot:{version:1,id:config.talkID,timeZone:config.timeZone}}
test('pilot requires explicit operator selection plus matching account/login/Talk/protocol/timezone/window',()=>{
  assert.equal(responsesPilotSelector(undefined,{rpc:()=>{}})(input),null)
  const select=responsesPilotSelector(JSON.stringify(config),{rpc:()=>{},now:()=>Date.parse('2026-12-03T17:00:00Z')})
  assert.equal(select({...input,pilot:undefined}),null)
  for(const changed of [{...input,grant:{...input.grant,owner:config.sessionID}}, {...input,grant:{...input.grant,sessionID:config.owner}},
    {...input,talkID:config.owner},{...input,pilot:{...input.pilot,timeZone:'UTC'}},{...input,pilot:{...input.pilot,version:2}}])assert.throws(()=>select(changed))
  assert.throws(()=>responsesPilotSelector(JSON.stringify(config),{rpc:()=>{},now:()=>Date.parse(config.expiresAt)})(input))
  assert.throws(()=>responsesPilotSelector(JSON.stringify(config),{rpc:()=>{},now:()=>Date.parse('2026-12-03T04:57:00Z')})(input))
})
test('server clock supplies local date; only get_day changes delegation and existing opening/audio survive',()=>{
  const select=responsesPilotSelector(JSON.stringify(config),{rpc:()=>{},now:()=>Date.parse('2026-12-03T04:00:00Z')})
  const chosen=select(input),payload={session:{model:'gpt-live-1',audio:{output:{voice:'meridian'}},instructions:'Existing opening policy',input:[{content:'Opening evidence'}]}}
  const result=chosen.configure(payload)
  assert.ok(result.session.instructions.startsWith(payload.session.instructions))
  assert.ok(result.session.delegation.responses.instructions.includes('2026-12-02'))
  assert.deepEqual(result.session.delegation.responses.tools.map(t=>t.name),['get_day'])
  assert.deepEqual(result.session.input,payload.session.input);assert.deepEqual(result.session.audio,payload.session.audio)
  assert.equal(chosen.deadline,Date.parse('2026-12-03T04:08:00Z'))
  assert.equal(chosen.acknowledgement.id,config.talkID)
})

test('trusted retest timer is shorter while default pilot duration and model configuration stay unchanged',()=>{
 const now=()=>Date.parse('2026-12-03T17:00:00Z'),rpc=()=>{}
 const limited=responsesPilotSelector(JSON.stringify({...config,maxCallSeconds:180}),{rpc,now})(input)
 assert.equal(limited.deadline,now()+180000)
 for(const value of [0,29,481,'180',NaN])assert.throws(()=>responsesPilotSelector(JSON.stringify({...config,maxCallSeconds:value}),{rpc,now}))
})
