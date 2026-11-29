import {OPENAI_PROJECT_ID} from '../../supabase/functions/_shared/openai-project.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {once} from 'node:events';
import {startupConfiguration,startConfiguredGateway} from './startup.mjs';
import {createLiveGateway} from './gateway.mjs';
const policy={leaseMs:60000,windowMs:3600000,maxLive:1,maxHTTP:1,maxOwnerStarts:10,maxGlobalStarts:10,maxOwnerLiveMs:120000,maxGlobalLiveMs:120000};
function configuration(file){return {OPENAI_PROJECT_ID,LIVE_GATEWAY_ENABLED:'1',GATEWAY_RENEWABLE_AUTH_ENABLED:'1',OPENAI_API_KEY:'synthetic-server-secret',SUPABASE_URL:'https://synthetic.supabase.co',SUPABASE_PUBLISHABLE_KEY:'sb_publishable_synthetic',GATEWAY_CONTROL_PATH:file,GATEWAY_CONTROL_POLICY:JSON.stringify(policy)};}
async function freePort(){const s=http.createServer();s.listen(0,'127.0.0.1');await once(s,'listening');const port=s.address().port;await new Promise(r=>s.close(r));return port;}
test('startup is disabled by default and requires explicit protected policy and local bind',()=>{
 for(const env of [{},{...configuration('/tmp/synthetic.sqlite'),GATEWAY_RENEWABLE_AUTH_ENABLED:undefined},{...configuration('/tmp/synthetic.sqlite'),GATEWAY_CONTROL_POLICY:undefined},{...configuration('/tmp/synthetic.sqlite'),BIND_HOST:'0.0.0.0'},{...configuration('/tmp/synthetic.sqlite'),GATEWAY_CONTROL_PATH:'relative'},{...configuration('/tmp/synthetic.sqlite'),GATEWAY_CONTROL_POLICY:JSON.stringify({...policy,leaseMs:1000})}])assert.throws(()=>startupConfiguration(env));
 const result=startupConfiguration(configuration('/tmp/synthetic.sqlite'));assert.equal(result.host,'127.0.0.1');assert.equal(result.policy.leaseMs,60000);
});
test('store is validated before gateway creation; errors never expose credentials or path',async()=>{
 const env=configuration('/tmp/synthetic-private-path.sqlite');let gateways=0,closed=false;
 await assert.rejects(startConfiguredGateway(env,{makeAuthenticator:()=>async()=>null,makeStore:()=>({call:async()=>{throw Error(env.OPENAI_API_KEY+env.GATEWAY_CONTROL_PATH);},close:async()=>closed=true}),makeGateway:()=>{gateways++;}}),error=>error.message==='Gateway startup refused'&&!error.message.includes(env.OPENAI_API_KEY));
 assert.equal(gateways,0);assert(closed);
});
test('configured local startup uses protected real store and never dials provider for rejected caller',async()=>{
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'gateway-startup-'));fs.chmodSync(dir,0o700);
 let runtime,dials=0;
 try{
  const env={...configuration(path.join(dir,'control.sqlite')),PORT:String(await freePort())};
  runtime=await startConfiguredGateway(env,{makeAuthenticator:()=>async()=>null,makeGateway:options=>createLiveGateway({...options,shutdownMs:20,connectUpstream:()=>{dials++;throw Error('Forbidden provider');},responsesFetch:async()=>{dials++;throw Error('Forbidden provider');}})});
  const url=`http://127.0.0.1:${env.PORT}`;const response=await fetch(url+'/v1/responses/organization',{method:'POST',headers:{Authorization:'Bearer synthetic.client.jwt','Content-Type':'application/json'},body:'{}'});
  assert.equal(response.status,401);await response.text();assert.equal(dials,0);assert.equal(fs.statSync(env.GATEWAY_CONTROL_PATH).mode&0o077,0);
  const first=runtime.shutdown();assert.equal(first,runtime.shutdown());await first;
 }finally{if(runtime)await runtime.shutdown();fs.rmSync(dir,{recursive:true,force:true});}
});

test('bind failure closes prepared store and returns only sanitized startup error',async()=>{
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'gateway-bind-failure-'));fs.chmodSync(dir,0o700);
 const occupied=http.createServer();occupied.listen(0,'127.0.0.1');await once(occupied,'listening');let closed=false;
 try{
  const env={...configuration(path.join(dir,'control.sqlite')),PORT:String(occupied.address().port)};
  await assert.rejects(startConfiguredGateway(env,{makeAuthenticator:()=>async()=>null,makeStore:()=>({call:async()=>true,close:async()=>closed=true}),makeGateway:options=>createLiveGateway({...options,shutdownMs:20,connectUpstream:()=>{throw Error('Provider forbidden');}})}),error=>error.message==='Gateway startup refused');
  assert(closed);
 }finally{await new Promise(r=>occupied.close(r));fs.rmSync(dir,{recursive:true,force:true});}
});
