import test from 'node:test'
import assert from 'node:assert/strict'
import {supervisorClient} from './supervisor-client.mjs'
const secret='synthetic-service-secret-at-least-32-chars'
test('supervisor destination rejects personal/private network and URL overrides',()=>{
 for(const url of ['http://service.example','https://127.0.0.1','https://host.ts.net','https://host.local','https://host.internal','https://host.lan','https://host.home.arpa','https://user@host.example','https://host.example/path','https://host.example?key=x'])assert.throws(()=>supervisorClient({url,secret}))
})
test('supervisor forwards a bounded setup only to configured managed origin',async()=>{
 const input={talkID:'synthetic',grant:{owner:'synthetic'}}
 const client=supervisorClient({url:'https://service.example',secret,fetcher:async(url,init)=>{
  assert.equal(String(url),'https://service.example/setup');assert.equal(init.redirect,'error')
  assert.equal(init.headers['X-Journal-Service-Secret'],secret)
  assert.deepEqual(JSON.parse(init.body),input);assert.ok(!init.body.includes(secret))
  return Response.json({supervised:true},{status:201})
 }})
 const result=await client(input,AbortSignal.timeout(1000));assert.equal(result.status,201);assert.deepEqual(await result.json(),{supervised:true})
})
