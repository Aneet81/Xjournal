import test from 'node:test'
import assert from 'node:assert/strict'
import {voiceDateContext} from './voice-date-context.mjs'

test('each call captures one immutable local date even across midnight and DST',()=>{
 for(const [start,end] of [['2026-12-06T04:59:59Z','2026-12-06T05:00:01Z'],['2026-03-08T06:59:59Z','2026-03-09T04:00:01Z'],['2026-11-01T05:59:59Z','2026-11-02T05:00:01Z']]){
  let now=Date.parse(start),reads=0
  const context=voiceDateContext('America/New_York',{now:()=>{reads++;return now}})
  const original=context.context;now=Date.parse(end)
  assert.equal(context.context,original);assert.equal(reads,1);assert.ok(Object.isFrozen(context))
  assert.equal(Object.hasOwn(context,'delay'),false);assert.equal(Object.hasOwn(context,'deadline'),false)
  assert.ok(context.context.includes('fixed reference for this entire call'))
 }
})
test('a new call after midnight gets its own starting local date',()=>{
 let now=Date.parse('2026-12-06T04:59:59Z')
 const first=voiceDateContext('America/New_York',{now:()=>now});now+=2000
 const second=voiceDateContext('America/New_York',{now:()=>now})
 assert.equal(first.key,'2026-12-05');assert.equal(second.key,'2026-12-06')
 assert.ok(first.context.includes('explicit date or correction'));assert.ok(first.context.includes('not a fresh wall-clock reading'))
})
test('date anchor uses the validated zone rather than the server calendar',()=>{
 const now=()=>Date.parse('2026-12-06T01:00:00Z')
 assert.equal(voiceDateContext('America/Los_Angeles',{now}).key,'2026-12-05')
 assert.equal(voiceDateContext('Pacific/Auckland',{now}).key,'2026-12-06')
 assert.throws(()=>voiceDateContext('invalid/zone',{now}))
})
