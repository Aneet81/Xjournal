import test from 'node:test'
import assert from 'node:assert/strict'
import {createServiceRPC} from '../../supabase/functions/_shared/service-rpc.mjs'

const rpcFor=response=>createServiceRPC({base:'https://fixture.supabase.co',key:'synthetic-server-role',fetcher:async()=>response})
test('void RPC success accepts PostgREST 204 while preserving JSON results',async()=>{
 assert.equal(await rpcFor(new Response(null,{status:204}))('touch_journal_service',{}),null)
 assert.deepEqual(await rpcFor(Response.json({allowNew:false}))('journal_service_readiness',{}),{allowNew:false})
})
test('missing JSON on a non-void response and failed HTTP remain errors',async()=>{
 await assert.rejects(rpcFor(new Response(''))('journal_service_readiness',{}))
 await assert.rejects(rpcFor(new Response(null,{status:503}))('touch_journal_service',{}),/Service coordination unavailable/)
})
