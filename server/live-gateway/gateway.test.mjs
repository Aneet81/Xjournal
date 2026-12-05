import test from 'node:test';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {ControlStore} from './control-store.mjs';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import http from 'node:http';
import WebSocket,{WebSocketServer} from 'ws';
import {createLiveGateway,validEvent} from './gateway.mjs';
import {ownerAuthenticator} from './auth.mjs';
import {responseHandler as sharedResponseHandler,validResponseRequest} from './responses.mjs';
// Mock only the external shared text connector; production forwards to the durable Edge adapter.
const mockResponder=fetcher=>({bytes,requestID,signal})=>fetcher('https://api.openai.com/v1/responses',{
 method:'POST',redirect:'error',signal,body:bytes,headers:{Authorization:`Bearer ${key}`,'Content-Type':'application/json',...(requestID?{'X-Client-Request-Id':requestID}:{})}});
function responseHandler(options){return sharedResponseHandler({...options,respond:mockResponder(options.fetcher??(async()=>assert.fail('Unexpected text dispatch')))})}
const jwt='synthetic.client.jwt',key='synthetic-server-provider-secret';
const owner='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const start={type:'session.start',event_id:'start-original',session:{model:'gpt-live-1',store:false,instructions:'Synthetic guide.',input:[],audio:{format:{type:'audio/pcm',rate:24000},output:{voice:'meridian'}},delegation:{type:'client',acknowledgement_delay_ms:800}}};
async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return `ws://127.0.0.1:${server.address().port}`;}
async function fixture(t,options={}){
  const provider=http.createServer(),wss=new WebSocketServer({server:provider});const url=await listen(provider);
  const received=[],headers=[],connections=[],upstreams=[];
  wss.on('connection',(socket,request)=>{headers.push(request.headers);connections.push(socket);socket.on('message',data=>{received.push(data.toString());socket.send(data.toString());});});
  let dials=0;
  const gateway=createLiveGateway({testLegacyVoice:true,respond:mockResponder(options.responsesFetch??(async()=>assert.fail('Unexpected text dispatch'))),shutdownMs:20,authenticate:async auth=>auth===`Bearer ${jwt}`?owner:null,openAIKey:key,
    connectUpstream:secret=>{dials++;const ws=new WebSocket(url,{headers:{Authorization:`Bearer ${secret}`}});upstreams.push(ws);return ws;},...options});
  const base=await listen(gateway.server);
  t.after(async()=>{await gateway.shutdown();for(const c of wss.clients)c.terminate();await new Promise(resolve=>wss.close(resolve));await new Promise(resolve=>provider.close(resolve));});
  return {base,gateway,received,headers,connections,upstreams,get dials(){return dials;}};
}
function client(base,headers={Authorization:`Bearer ${jwt}`},path='/v1/live/sessions'){const ws=new WebSocket(base+path,{headers});ws.on('error',()=>{});return ws;}
async function open(ws){await once(ws,'open');return ws;}
async function rejected(ws){return new Promise((resolve,reject)=>{const timer=setTimeout(()=>reject(Error('No handshake rejection')),2000);ws.on('unexpected-response',(_,r)=>{r.resume();clearTimeout(timer);ws.terminate();resolve(r.statusCode);});});}
async function echo(ws,text){const next=once(ws,'message');ws.send(text);return (await next)[0].toString();}

test('actual socket relay preserves script events, repetitions, audio and final events; credentials stay separated',{timeout:5000},async t=>{
 const f=await fixture(t),ws=await open(client(f.base));
 const first=JSON.stringify(start);assert.equal(await echo(ws,first),first);
 assert.equal(f.headers[0].authorization,`Bearer ${key}`);assert.notEqual(f.headers[0].authorization,`Bearer ${jwt}`);
 const events=[{type:'session.input_audio.append',audio:'AAECAwQ='},{type:'session.thinking.append',event_id:'memory-A',delegation_id:null,content:'Historical report, not today.'},{type:'session.commentary.append',event_id:'greeting',delegation_id:null,content:'I tried. I tried.'},{type:'session.close'}];
 for(const event of events){const text=JSON.stringify(event);assert.equal(await echo(ws,text),text);}
 const delivered=[];ws.on('message',d=>delivered.push(d.toString()));const closed=once(ws,'close');
 const tail='{"type":"session.output_transcript.delta","delta":"Late original words."}';
 const final='{"type":"session.closed","usage":{"seconds":12.3}}';
 f.connections[0].send(tail);f.connections[0].send(final);f.connections[0].close(1000);
 await closed;assert.deepEqual(delivered,[tail,final]);assert.equal(f.received.length,5);
 assert(!f.received.join('').includes(key));
});
test('missing/invalid JWT and token query injection never open provider',{timeout:5000},async t=>{
 const f=await fixture(t);
 for(const [headers,path] of [[{},'/v1/live/sessions'],[{Authorization:'Bearer bad'},'/v1/live/sessions'],[{Authorization:`Bearer ${jwt}`},'/v1/live/sessions?token=secret']])assert.equal(await rejected(client(f.base,headers,path)),401);
 assert.equal(f.dials,0);
});
test('owner reservations block concurrent same-account upstreams; other owners have isolated sockets',{timeout:5000},async t=>{
 const f=await fixture(t,{authenticate:async auth=>auth==='Bearer other.jwt'?'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb':auth===`Bearer ${jwt}`?owner:null});
 const a=await open(client(f.base));assert.equal(await rejected(client(f.base)),429);
 const b=await open(client(f.base,{Authorization:'Bearer other.jwt'}));
 await echo(a,JSON.stringify(start));await echo(b,JSON.stringify(start));
 const message='{"type":"session.thinking.append","delegation_id":null,"content":"Only account A."}';
 let leaked=false;b.on('message',()=>{leaked=true;});assert.equal(await echo(a,message),message);
 await new Promise(resolve=>setTimeout(resolve,20));assert.equal(leaked,false);assert.equal(f.dials,2);
});
test('model, recording, voice and delegation changes fail closed before forwarding',{timeout:5000},async t=>{
 for(const patch of [{model:'different-model'},{store:true},{delegation:{type:'responses'}},{audio:{format:{type:'audio/pcm',rate:24000},output:{voice:'another-voice'}}}]){
  const f=await fixture(t),ws=await open(client(f.base));const closed=once(ws,'close');ws.send(JSON.stringify({...start,session:{...start.session,...patch}}));assert.equal((await closed)[0],1008);assert.equal(f.received.length,0);
 }
 assert.equal(validEvent(Buffer.from('{bad'),false),false);
 assert.equal(validEvent(Buffer.from('{"type":"session.close"}'),false),false);
 assert.equal(validEvent(Buffer.from(JSON.stringify(start)),true),false);
});
test('client disconnect closes provider without retry/replay',{timeout:5000},async t=>{
 const f=await fixture(t),ws=await open(client(f.base));await echo(ws,JSON.stringify(start));
 const ended=once(f.connections[0],'close');ws.close();await ended;assert.equal(f.dials,1);
});
test('oversized frames fail closed and provider errors do not expose credentials',{timeout:5000},async t=>{
 const f=await fixture(t,{maxPayload:512});const ws=await open(client(f.base));await echo(ws,JSON.stringify(start));const closed=once(ws,'close');ws.send('x'.repeat(1024));await closed;
 const broken=await fixture(t,{connectUpstream:()=>new WebSocket('ws://127.0.0.1:1')});assert.equal(await rejected(client(broken.base)),502);
});
test('hung authentication times out and frees pending capacity',{timeout:5000},async t=>{
 let hang=true;
 const f=await fixture(t,{handshakeMs:30,maxPending:1,authenticate:async()=>hang?new Promise(()=>{}):owner});
 assert.equal(await rejected(client(f.base)),504);hang=false;
 const ws=await open(client(f.base));assert.equal(await echo(ws,JSON.stringify(start)),JSON.stringify(start));
});
test('server auth adapter verifies user and owner using caller JWT, never user_metadata',{timeout:5000},async()=>{
 const calls=[];let allowed=true,confirmed=true;
 const authenticate=ownerAuthenticator({supabaseURL:'https://fixture.supabase.co',publishableKey:'sb_publishable_synthetic',fetcher:async(url,init)=>{
  calls.push([url.href,init]);if(url.pathname.endsWith('/hwmt_backend_settings'))return Response.json([{ai_consent_version:1,ai_consent_id:'dddddddd-dddd-4ddd-8ddd-dddddddddddd'}]);return new Response(JSON.stringify(url.pathname.endsWith('/user')?{id:owner,email_confirmed_at:confirmed?'2026-01-01':null,user_metadata:{admin:true}}:url.pathname.endsWith('/journal_gateway_access')?{owner,sessionID:'cccccccc-cccc-4ccc-8ccc-cccccccccccc',expiresAt:Date.now()+60000}:allowed),{status:200});
 }});
 assert.equal((await authenticate(`Bearer ${jwt}`)).owner,owner);assert.equal(calls.length,4);
 for(const [url,init] of calls){assert(url.startsWith('https://fixture.supabase.co/'));assert.equal(init.headers.Authorization,`Bearer ${jwt}`);assert(!JSON.stringify(init).includes(key));assert.equal(init.redirect,'error');}
 allowed=false;assert.equal(await authenticate(`Bearer ${jwt}`),null);
 confirmed=false;assert.equal(await authenticate(`Bearer ${jwt}`),null);
 confirmed=true;allowed=true;const before=calls.length;assert.equal(await authenticate('Bearer sk-not-a-session'),null);assert.equal(calls.length,before);
 assert.throws(()=>ownerAuthenticator({supabaseURL:'https://evil.invalid',publishableKey:'sb_publishable_synthetic'}));
});

test('outgoing backpressure closes both sockets rather than dropping audio',{timeout:5000},async t=>{
 const f=await fixture(t,{maxBuffer:512}),ws=await open(client(f.base));
 Object.defineProperty(f.upstreams[0],'bufferedAmount',{get:()=>1024});
 const closed=once(ws,'close');ws.send(JSON.stringify(start));assert.equal((await closed)[0],1013);assert.equal(f.received.length,0);
});

test('Auth-server nonowner, unconfirmed and expired responses reject before provider dial',{timeout:5000},async t=>{
 for(const condition of ['nonowner','unconfirmed','expired']){
  const calls=[];
  const authenticate=ownerAuthenticator({supabaseURL:'https://fixture.supabase.co',publishableKey:'sb_publishable_synthetic',fetcher:async(url)=>{
   calls.push(url.pathname);
   if(url.pathname.endsWith('/hwmt_backend_settings'))return Response.json([{ai_consent_version:1,ai_consent_id:'dddddddd-dddd-4ddd-8ddd-dddddddddddd'}]);
   if(url.pathname.endsWith('/user'))return new Response(JSON.stringify({id:owner,email_confirmed_at:condition==='unconfirmed'?null:'2026-01-01'}),{status:condition==='expired'?401:200});
   return new Response('false',{status:200});
  }});
  const f=await fixture(t,{authenticate});assert.equal(await rejected(client(f.base)),401);assert.equal(f.dials,0);
  assert.equal(calls.length,condition==='nonowner'?2:1);
 }
});

test('HTTP organization forwards one complete 100k+ script unchanged with server credentials and usage',async t=>{
 const script='User: '+ 'I tried. 静かな朝 🙂\n'.repeat(9000)+'Assistant: How was it?';
 const body={model:'gpt-6-luna',store:false,instructions:'Organize original wording.',input:script,text:{format:{type:'json_schema',name:'full_session_journal',strict:true,schema:{type:'object'}}}};
 const bytes=JSON.stringify(body),result=JSON.stringify({id:'synthetic-response',status:'completed',usage:{input_tokens:100,output_tokens:20},output:[]});let calls=0;
 const f=await fixture(t,{responsesFetch:async(url,options)=>{
  calls++;assert.equal(url,'https://api.openai.com/v1/responses');assert.equal(options.headers.Authorization,`Bearer ${key}`);assert.equal(options.body.toString(),bytes);assert.equal(options.headers['X-Client-Request-Id'],'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');return new Response(result);
 }});
 const response=await fetch(f.base.replace('ws:','http:')+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json','X-Client-Request-Id':'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'},body:bytes});
 assert.equal(response.status,200);assert.equal(await response.text(),result);assert.equal(response.headers.get('cache-control'),'no-store');assert.equal(calls,1);
});
test('HTTP auth, tools, model, destination and payload failures never dial provider',async t=>{
 let calls=0;const f=await fixture(t,{responsesFetch:async()=>{calls++;return new Response('{}');}});
 const body={model:'gpt-6-luna',store:false,instructions:'Synthetic',input:'User: Hi.',text:{format:{type:'json_schema',name:'full_session_journal',strict:true,schema:{type:'object'}}}};
 const post=async(b,auth=`Bearer ${jwt}`,path='/v1/responses/organization')=>fetch(f.base.replace('ws:','http:')+path,{method:'POST',headers:{Authorization:auth,'Content-Type':'application/json'},body:JSON.stringify(b)});
 for(const [b,auth,path,status] of [[body,'Bearer bad',undefined,401],[{...body,tools:[{type:'web_search'}]},undefined,undefined,400],[{...body,model:'other'},undefined,undefined,400],[body,undefined,'/v1/responses/organization?url=evil',404],[{...body,input:'x'.repeat(2*1024*1024)},undefined,undefined,413]]){
  const r=await post(b,auth,path);assert.equal(r.status,status);await r.text();
 }assert.equal(calls,0);
});
test('HTTP upstream failure is sanitized and never automatically retried',async t=>{
 let calls=0;const f=await fixture(t,{responsesFetch:async()=>{calls++;return new Response('private error '+key,{status:500});}});
 const body={model:'gpt-4o-mini',store:false,instructions:'Select quotes.',input:'Synthetic',max_output_tokens:1800,text:{format:{type:'json_schema',name:'single_day_memory',strict:true,schema:{type:'object'}}}};
 const r=await fetch(f.base.replace('ws:','http:')+'/v1/responses/dayMemoryEvidence',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(body)});
 assert.equal(r.status,502);assert(!((await r.text()).includes(key)));assert.equal(calls,1);
});

const syntheticBody={model:'gpt-6-luna',store:false,instructions:'Synthetic',input:'User: Original.',text:{format:{type:'json_schema',name:'full_session_journal',strict:true,schema:{type:'object'}}}};
test('HTTP deadline releases hung auth/body/provider capacity and shutdown aborts in-flight work',{timeout:5000},async t=>{
 for(const mode of ['auth','body','provider']){
  let calls=0;
  const handler=responseHandler({openAIKey:key,timeoutMs:40,maxRequests:1,authenticate:async()=>mode==='auth'&&calls++===0?new Promise(()=>{}):owner,
   fetcher:async()=>mode==='provider'?new Promise(()=>{}):new Response('{}')});
  const server=http.createServer(handler),base=(await listen(server)).replace('ws:','http:');
  try {
   if(mode==='body'){
    const result=new Promise((resolve,reject)=>{const req=http.request(base+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'}},r=>{r.resume();r.on('end',()=>resolve(r.statusCode));});req.on('error',reject);req.write('{');});
    assert.equal(await result,504);
   }else{
    const r=await fetch(base+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)});assert.equal(r.status,504);await r.text();
   }
   // Freed admission must not remain at429 after a deadline.
   const r=await fetch(base+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)});assert.notEqual(r.status,429);await r.text();
  }finally{handler.shutdown();server.closeAllConnections();await new Promise(r=>server.close(r));}
 }
});
test('HTTP policies accept current operation schema names and reject item references',()=>{
 for(const [op,model,name] of [['organization','gpt-6-luna','full_session_journal'],['dayMemoryEvidence','gpt-4o-mini','single_day_memory'],['reflection','gpt-6-luna','journal_hwmt_batch'],['reflection','gpt-6-luna','mirror_daily_finding']]){
  const body={...syntheticBody,model,text:{format:{...syntheticBody.text.format,name}}};assert(validResponseRequest(body,op));assert(!validResponseRequest({...body,input:[{type:'item_reference',id:'private-other-response'}]},op));
 }
});

test('HTTP same-owner work is bounded while distinct owners remain isolated',async t=>{
 const pending=[];
 const f=await fixture(t,{authenticate:async auth=>auth==='Bearer other.jwt'?'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb':auth===`Bearer ${jwt}`?owner:null,
  responsesFetch:async(_,options)=>new Promise(resolve=>pending.push({resolve,input:JSON.parse(options.body).input}))});
 const post=(input,auth=`Bearer ${jwt}`)=>fetch(f.base.replace('ws:','http:')+'/v1/responses/organization',{method:'POST',headers:{Authorization:auth,'Content-Type':'application/json'},body:JSON.stringify({...syntheticBody,input})});
 const a=post('User: Owner A synthetic.');while(pending.length<1)await new Promise(r=>setImmediate(r));
 const blocked=await post('User: Duplicate A.');assert.equal(blocked.status,429);await blocked.text();
 const b=post('User: Owner B synthetic.','Bearer other.jwt');while(pending.length<2)await new Promise(r=>setImmediate(r));
 for(const item of pending)item.resolve(new Response(JSON.stringify({input:item.input})));
 assert.equal((await (await a).json()).input,'User: Owner A synthetic.');assert.equal((await (await b).json()).input,'User: Owner B synthetic.');
});
test('HTTP shutdown aborts provider wait and oversized reply is rejected without truncation',{timeout:5000},async()=>{
 let entered=false,signal;
 const handler=responseHandler({openAIKey:key,authenticate:async()=>owner,fetcher:async(_,options)=>{entered=true;signal=options.signal;return new Promise(()=>{});}});
 const server=http.createServer(handler),base=(await listen(server)).replace('ws:','http:');
 const options={method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)};
 try{const pending=fetch(base+'/v1/responses/organization',options);while(!entered)await new Promise(r=>setImmediate(r));handler.shutdown();const r=await pending;assert.equal(r.status,504);await r.text();assert(signal.aborted);}
 finally{server.closeAllConnections();await new Promise(r=>server.close(r));}
 const large=responseHandler({openAIKey:key,authenticate:async()=>owner,maxReply:10,fetcher:async()=>new Response('x'.repeat(11))});
 const second=http.createServer(large),url=(await listen(second)).replace('ws:','http:');
 try{const r=await fetch(url+'/v1/responses/organization',options);assert.equal(r.status,502);assert(!((await r.text()).includes('xxxxxxxxxxx')));}
 finally{large.shutdown();second.closeAllConnections();await new Promise(r=>second.close(r));}
});

test('Live session.start deadline closes unused paid socket and releases owner reservation',{timeout:5000},async t=>{
 const f=await fixture(t,{startMs:25,closeMs:20});const ws=await open(client(f.base));
 assert.equal((await once(ws,'close'))[0],1008);assert.equal(f.received.length,0);
 if(f.upstreams[0].readyState!==WebSocket.CLOSED)await once(f.upstreams[0],'close');
 const next=await open(client(f.base));assert.equal(await echo(next,JSON.stringify(start)),JSON.stringify(start));next.close();
});
test('transport heartbeat retains responsive peers and closes an unresponsive peer',{timeout:5000},async t=>{
 const f=await fixture(t,{heartbeatMs:20,heartbeatTimeoutMs:20,closeMs:20});
 const responsive=await open(client(f.base));await echo(responsive,JSON.stringify(start));
 await new Promise(r=>setTimeout(r,85));assert.equal(responsive.readyState,WebSocket.OPEN);
 const done=once(responsive,'close');responsive.close();await done;if(f.upstreams[0].readyState!==WebSocket.CLOSED)await once(f.upstreams[0],'close');
 const unresponsive=new WebSocket(f.base+'/v1/live/sessions',{headers:{Authorization:`Bearer ${jwt}`},autoPong:false});unresponsive.on('error',()=>{});
 await open(unresponsive);await echo(unresponsive,JSON.stringify(start));assert.equal((await once(unresponsive,'close'))[0],1011);
});
test('graceful drain admits no replacement, preserves final captions and closes once',{timeout:5000},async t=>{
 const f=await fixture(t,{shutdownMs:300,closeMs:20}),ws=await open(client(f.base));await echo(ws,JSON.stringify(start));
 const events=[];ws.on('message',d=>events.push(d.toString()));
 const draining=f.gateway.shutdown();assert.equal(draining,f.gateway.shutdown());
 f.connections[0].send('{"type":"session.output_transcript.delta","delta":"Final synthetic words."}');
 f.connections[0].send('{"type":"session.closed"}');const closed=once(ws,'close');f.connections[0].close(1000);
 await closed;await draining;assert.deepEqual(events,['{"type":"session.output_transcript.delta","delta":"Final synthetic words."}','{"type":"session.closed"}']);
});
test('shutdown deadline terminates continuing voice and cancels hung HTTP work',{timeout:5000},async t=>{
 let entered=false,signal;
 const f=await fixture(t,{shutdownMs:30,closeMs:20,responsesFetch:async(_,o)=>{entered=true;signal=o.signal;return new Promise(()=>{});}});
 const ws=await open(client(f.base));await echo(ws,JSON.stringify(start));const closed=once(ws,'close');
 const response=fetch(f.base.replace('ws:','http:')+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)}).catch(()=>null);
 while(!entered)await new Promise(r=>setImmediate(r));
 await f.gateway.shutdown();await closed;await response;assert(signal.aborted);
});
test('HTTP drain rejects new requests while preserving already dispatched response',{timeout:5000},async()=>{
 let release,entered=false;
 const handle=responseHandler({openAIKey:key,authenticate:async()=>owner,fetcher:async()=>{entered=true;return new Promise(r=>{release=r;});}});
 const server=http.createServer(handle),url=(await listen(server)).replace('ws:','http:')+'/v1/responses/organization';
 const options={method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)};
 try {
  const first=fetch(url,options);while(!entered)await new Promise(r=>setImmediate(r));handle.drain();
  const denied=await fetch(url,options);assert.equal(denied.status,503);await denied.text();
  release(new Response('{"status":"completed","usage":{"input_tokens":1}}'));
  const r=await first;assert.equal(r.status,200);assert.equal((await r.json()).usage.input_tokens,1);
 }finally{handle.shutdown();server.closeAllConnections();await new Promise(r=>server.close(r));}
});

test('closing provider retains owner capacity until bounded forced cleanup',{timeout:5000},async t=>{
 const f=await fixture(t,{closeMs:50}),ws=await open(client(f.base));await echo(ws,JSON.stringify(start));
 // A peer that does not finish its closing handshake must not free a paid slot early.
 f.upstreams[0].close=()=>{};
 const closed=once(ws,'close');ws.close();await closed;
 assert.equal(await rejected(client(f.base)),429);
 if(f.upstreams[0].readyState!==WebSocket.CLOSED)await once(f.upstreams[0],'close');
 const next=await open(client(f.base));assert.equal(await echo(next,JSON.stringify(start)),JSON.stringify(start));
 f.upstreams[0].emit('close',1000);assert.equal(await rejected(client(f.base)),429);next.close();
});

const sharedPolicy={leaseMs:500,windowMs:10000,maxLive:1,maxHTTP:1,maxOwnerStarts:20,maxGlobalStarts:30,maxOwnerLiveMs:10000,maxGlobalLiveMs:20000};
function controls(t,p=sharedPolicy){const dir=fs.mkdtempSync(path.join(os.tmpdir(),'gateway-renewal-'));fs.chmodSync(dir,0o700);const file=path.join(dir,'controls.sqlite'),store=new ControlStore(file,p);t.after(async()=>{await store.close();fs.rmSync(dir,{recursive:true,force:true});});return {store,file};}
async function waitUntil(ready){const until=Date.now()+3000;while(!ready()&&Date.now()<until)await new Promise(r=>setTimeout(r,2));assert(ready(),'Timed out');}
async function openControlled(base){const ws=client(base),events=[];ws.on('message',d=>events.push(JSON.parse(d)));await open(ws);await waitUntil(()=>events.some(e=>e.type==='gateway.auth.required'));return {ws,events};}
test('renewed fresh JWT retains one provider socket and gateway controls never reach model',{timeout:5000},async t=>{
 const {store}=controls(t),f=await fixture(t,{controlStore:store,authenticate:async auth=>['Bearer '+jwt,'Bearer refreshed.synthetic.jwt'].includes(auth)?owner:null});
 const {ws,events}=await openControlled(f.base);const challenge=events.find(e=>e.type==='gateway.auth.required');
 await echo(ws,JSON.stringify(start));
 ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:challenge.nonce,authorization:'Bearer refreshed.synthetic.jwt'}));
 await waitUntil(()=>events.filter(e=>e.type==='gateway.auth.required').length===2);
 assert.equal(f.dials,1);assert.equal(f.received.length,1);assert(!f.received.join('').includes('refreshed.synthetic.jwt'));
 const closed=once(ws,'close');ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:challenge.nonce,authorization:'Bearer refreshed.synthetic.jwt'}));await closed; // Stale nonce cannot renew again.
});
test('missing renewal and cross-owner renewal fail closed without provider replay',{timeout:5000},async t=>{
 for(const mode of ['missing','different-owner','malformed']){
  const {store}=controls(t,{...sharedPolicy,leaseMs:100});const f=await fixture(t,{controlStore:store,authenticate:async auth=>auth==='Bearer other.synthetic.jwt'?'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb':owner});
  const {ws,events}=await openControlled(f.base),closed=once(ws,'close');
  await echo(ws,JSON.stringify(start));
  if(mode==='different-owner')ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:events[0].nonce,authorization:'Bearer other.synthetic.jwt'}));
  if(mode==='malformed')ws.send('{"type":123}');
  await closed;assert.equal(f.dials,1);assert.equal(f.received.length,1);
 }
});
test('operator revocation from another worker closes active Live and prevents reentry',{timeout:5000},async t=>{
 const {store,file}=controls(t),other=new ControlStore(file,sharedPolicy);t.after(()=>other.close());const f=await fixture(t,{controlStore:store});
 const {ws}=await openControlled(f.base);await echo(ws,JSON.stringify(start));const closed=once(ws,'close');
 await other.revoke(owner);await closed;assert.equal(await rejected(client(f.base)),429);assert.equal(f.dials,1);
});
// Only the HTTP lease clock advances; real HTTP and SQLite worker acknowledgments are still awaited.
class LeaseClock {
 constructor(){this.time=Date.now();this.sequence=0;this.tasks=new Map()}
 now=()=>this.time
 schedule=(fn,ms,repeat)=>{const h={id:++this.sequence,unref(){}};this.tasks.set(h.id,{h,fn,at:this.time+ms,repeat});return h}
 setTimeout=(fn,ms)=>this.schedule(fn,ms,0)
 setInterval=(fn,ms)=>this.schedule(fn,ms,ms)
 clearTimeout=h=>{if(h)this.tasks.delete(h.id)}
 clearInterval=this.clearTimeout
 async advance(ms){
  const end=this.time+ms
  while(true){
   const task=[...this.tasks.values()].filter(x=>x.at<=end).sort((a,b)=>a.at-b.at||a.h.id-b.h.id)[0]
   if(!task)break
   this.time=task.at
   if(task.repeat)task.at+=task.repeat;else this.tasks.delete(task.h.id)
   await task.fn()
  }
  this.time=end
 }
}
test('shared HTTP admission applies across gateways and accepted work renews until completion',{timeout:5000},async t=>{
 const clock=new LeaseClock(),policy={...sharedPolicy,leaseMs:100}
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'gateway-clock-'));fs.chmodSync(dir,0o700)
 const file=path.join(dir,'controls.sqlite'),store=new ControlStore(file,policy,{now:clock.now}),other=new ControlStore(file,policy,{now:clock.now})
 t.after(async()=>{await other.close();await store.close();fs.rmSync(dir,{recursive:true,force:true})})
 let release,entered=false,renewals=0,secondDispatches=0
 const renew=store.renew.bind(store);store.renew=async(...args)=>{const result=await renew(...args);renewals++;return result}
 const a=await fixture(t,{controlStore:store,responseClock:clock,responsesFetch:async()=>{entered=true;return new Promise(r=>release=r)}})
 const b=await fixture(t,{controlStore:other,responseClock:clock,responsesFetch:async()=>{secondDispatches++;return new Response('{}')}})
 const options={method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)}
 const first=fetch(a.base.replace('ws:','http:')+'/v1/responses/organization',options);await waitUntil(()=>entered)
 await clock.advance(220);assert.equal(renewals,4)
 const denied=await fetch(b.base.replace('ws:','http:')+'/v1/responses/organization',options);assert.equal(denied.status,429);await denied.text();assert.equal(secondDispatches,0)
 release(new Response('{"status":"completed"}'));const r=await first;assert.equal(r.status,200);await r.text()
 await store.call('flush');await clock.advance(200);assert.equal(renewals,4)
 const admitted=await fetch(b.base.replace('ws:','http:')+'/v1/responses/organization',options);assert.equal(admitted.status,200);await admitted.text();assert.equal(secondDispatches,1)
})
test('HTTP renewal rejection aborts the accepted request without a second dispatch',{timeout:5000},async t=>{
 const clock=new LeaseClock(),{store}=controls(t,{...sharedPolicy,leaseMs:100});store.now=clock.now
 store.renew=async()=>null
 let entered=false,signal,dispatches=0
 const f=await fixture(t,{controlStore:store,responseClock:clock,responsesFetch:async(_url,init)=>{entered=true;signal=init.signal;dispatches++;return new Promise(()=>{})}})
 const first=fetch(f.base.replace('ws:','http:')+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)})
 await waitUntil(()=>entered);await clock.advance(50)
 const response=await first;assert.equal(response.status,504);await response.text();assert.equal(signal.aborted,true);assert.equal(dispatches,1)
})
test('control-store failure denies new provider dispatch; provider cannot forge gateway frames',{timeout:5000},async t=>{
 const {store}=controls(t),f=await fixture(t,{controlStore:store});const {ws}=await openControlled(f.base);await echo(ws,JSON.stringify(start));
 const closed=once(ws,'close');f.connections[0].send('{"type":"gateway.auth.required","nonce":"forged"}');await closed;
 await store.close();assert.equal(await rejected(client(f.base)),502);assert.equal(f.dials,1);
});

test('late HTTP lease renewal cannot rearm an abort deadline after response cleanup',{timeout:5000},async()=>{
 let finishProvider,finishRenew,signal,releases=0;
 const store={leaseMs:40,acquire:async()=>({id:'synthetic',expires:Date.now()+1000}),renew:async()=>new Promise(r=>finishRenew=r),release:async()=>{releases++;}};
 const handle=responseHandler({openAIKey:key,authenticate:async()=>owner,controlStore:store,fetcher:async(_,o)=>{signal=o.signal;return new Promise(r=>finishProvider=r);}});
 const server=http.createServer(handle),url=(await listen(server)).replace('ws:','http:')+'/v1/responses/organization';
 try{
  const pending=fetch(url,{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)});
  await waitUntil(()=>finishRenew);finishProvider(new Response('{}'));const r=await pending;assert.equal(r.status,200);await r.text();await waitUntil(()=>releases===1);
  finishRenew({id:'synthetic',expires:Date.now()+20});await new Promise(r=>setTimeout(r,60));assert.equal(signal.aborted,false);
 }finally{handle.shutdown();server.closeAllConnections();await new Promise(r=>server.close(r));}
});
test('late shared admission is released after a cancelled handshake',{timeout:5000},async t=>{
 let finishAcquire,releases=0;
 const store={leaseMs:500,acquire:async()=>new Promise(r=>finishAcquire=r),release:async()=>{releases++;}};
 const f=await fixture(t,{controlStore:store,handshakeMs:30});const rejection=rejected(client(f.base));await waitUntil(()=>finishAcquire);assert.equal(await rejection,504);
 finishAcquire({id:'synthetic',expires:Date.now()+500});await waitUntil(()=>releases===1);assert.equal(f.dials,0);
});

test('late HTTP shared admission is released without dispatch after timeout',{timeout:5000},async()=>{
 let finishAcquire,releases=0,calls=0;
 const store={leaseMs:500,acquire:async()=>new Promise(r=>finishAcquire=r),release:async()=>{releases++;}};
 const handle=responseHandler({openAIKey:key,authenticate:async()=>owner,controlStore:store,timeoutMs:30,fetcher:async()=>{calls++;return new Response('{}');}});
 const server=http.createServer(handle),url=(await listen(server)).replace('ws:','http:')+'/v1/responses/organization';
 try{
  const response=fetch(url,{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)});
  await waitUntil(()=>finishAcquire);const r=await response;assert.equal(r.status,504);await r.text();finishAcquire({id:'synthetic',expires:Date.now()+500});await waitUntil(()=>releases===1);assert.equal(calls,0);
 }finally{handle.shutdown();server.closeAllConnections();await new Promise(r=>server.close(r));}
});
test('revocation during suspended fresh-token verification cannot revive a closed call',{timeout:5000},async t=>{
 const {store}=controls(t);let finishAuth,verifying=false;
 const f=await fixture(t,{controlStore:store,authenticate:async auth=>auth==='Bearer held.synthetic.jwt'?new Promise(r=>{verifying=true;finishAuth=r;}):owner});
 const {ws,events}=await openControlled(f.base);await echo(ws,JSON.stringify(start));
 ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:events[0].nonce,authorization:'Bearer held.synthetic.jwt'}));await waitUntil(()=>verifying);
 const closed=once(ws,'close');await store.revoke(owner);await closed;const count=events.length;finishAuth(owner);await new Promise(r=>setTimeout(r,20));assert.equal(events.length,count);assert.equal(f.dials,1);assert.equal(f.received.length,1);
});

const loginID='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
function loginGrant(expiresAt=Date.now()+1000,sessionID=loginID){return {owner,sessionID,expiresAt};}
test('authoritative RPC rejects removed, disabled, missing or expired sessions even if owner RPC passes',async()=>{
 for(const state of ['removed','disabled','missing-rpc','expired','wrong-owner','valid']){
  const authenticate=ownerAuthenticator({supabaseURL:'https://fixture.supabase.co',publishableKey:'sb_publishable_synthetic',fetcher:async(url)=>{
   if(url.pathname.endsWith('/hwmt_backend_settings'))return Response.json([{ai_consent_version:1,ai_consent_id:'dddddddd-dddd-4ddd-8ddd-dddddddddddd'}]);
   if(url.pathname.endsWith('/user'))return new Response(JSON.stringify({id:owner,email_confirmed_at:'2026-01-01'}));
   if(url.pathname.endsWith('/is_journal_owner'))return new Response('true');
   if(state==='missing-rpc')return new Response('{}',{status:404});
   const grant=['removed','disabled'].includes(state)?null:state==='expired'?loginGrant(Date.now()-1):state==='wrong-owner'?{...loginGrant(),owner:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'}:loginGrant();return new Response(JSON.stringify(grant));
  }});
  const result=await authenticate(`Bearer ${jwt}`);assert.equal(!!result,state==='valid');
 }
});
test('session token expiry stops Live; a new login cannot renew an old login call',{timeout:5000},async t=>{
 for(const mode of ['expiry','new-login']){
  const {store}=controls(t),until=Date.now()+250;
  const f=await fixture(t,{controlStore:store,authenticate:async auth=>mode==='new-login'&&auth==='Bearer next.login.jwt'?loginGrant(Date.now()+1000,'dddddddd-dddd-4ddd-8ddd-dddddddddddd'):loginGrant(mode==='expiry'?until:Date.now()+1000)});
  const {ws,events}=await openControlled(f.base);await echo(ws,JSON.stringify(start));const closed=once(ws,'close');
  if(mode==='new-login')ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:events[0].nonce,authorization:'Bearer next.login.jwt'}));
  await closed;assert.equal(f.dials,1);assert.equal(f.received.length,1);
 }
});
test('removed login closes active Live and old token reconnect is denied',{timeout:5000},async t=>{
 const {store}=controls(t);let active=true;
 const f=await fixture(t,{controlStore:store,authenticate:async()=>active?loginGrant():null});const {ws}=await openControlled(f.base);await echo(ws,JSON.stringify(start));const closed=once(ws,'close');active=false;await closed;
 assert.equal(await rejected(client(f.base)),401);assert.equal(f.dials,1);
});
test('stale expiry check cannot close a successfully refreshed current login',{timeout:5000},async t=>{
 const {store}=controls(t);let oldCalls=0,finishOld;
 const f=await fixture(t,{controlStore:store,authenticate:async auth=>auth===`Bearer ${jwt}`&&++oldCalls===3?new Promise(r=>finishOld=r):loginGrant()});
 const {ws,events}=await openControlled(f.base);await echo(ws,JSON.stringify(start));await waitUntil(()=>finishOld);
 ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:events[0].nonce,authorization:'Bearer refreshed.login.jwt'}));await waitUntil(()=>events.filter(e=>e.type==='gateway.auth.required').length===2);
 finishOld(null);await new Promise(r=>setTimeout(r,20));assert.equal(ws.readyState,WebSocket.OPEN);assert.equal(f.dials,1);ws.close();
});
test('disabled account cannot receive a completed in-flight AI result',{timeout:5000},async t=>{
 const {store}=controls(t);let active=true,finishProvider,entered=false;
 const f=await fixture(t,{controlStore:store,authenticate:async()=>active?loginGrant():null,responsesFetch:async()=>{entered=true;return new Promise(r=>finishProvider=r);}});
 const pending=fetch(f.base.replace('ws:','http:')+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)});
 await waitUntil(()=>entered);active=false;finishProvider(new Response('{"status":"completed","output":"synthetic private result"}'));const r=await pending;assert.equal(r.status,401);assert(!((await r.text()).includes('synthetic private result')));
});
test('expired authority while shared admission waits never dispatches provider',{timeout:5000},async t=>{
 let finishAcquire;const store={leaseMs:500,acquire:async()=>new Promise(r=>finishAcquire=r),release:async()=>{}};
 const f=await fixture(t,{controlStore:store,authenticate:async()=>loginGrant(Date.now()+20)});const pending=rejected(client(f.base));await waitUntil(()=>finishAcquire);await new Promise(r=>setTimeout(r,30));finishAcquire({id:'synthetic',expires:Date.now()+500});assert.equal(await pending,401);assert.equal(f.dials,0);
});

test('throwing old-token check after renewal cannot close current login',{timeout:5000},async t=>{
 const {store}=controls(t);let oldCalls=0,rejectOld;
 const f=await fixture(t,{controlStore:store,authenticate:async auth=>auth===`Bearer ${jwt}`&&++oldCalls===3?new Promise((_,reject)=>rejectOld=reject):loginGrant()});
 const {ws,events}=await openControlled(f.base);await echo(ws,JSON.stringify(start));await waitUntil(()=>rejectOld);
 ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:events[0].nonce,authorization:'Bearer refreshed.login.jwt'}));await waitUntil(()=>events.filter(e=>e.type==='gateway.auth.required').length===2);
 rejectOld(Error('Synthetic old Auth failure'));await new Promise(r=>setTimeout(r,20));assert.equal(ws.readyState,WebSocket.OPEN);assert.equal(f.dials,1);ws.close();
});
test('revocation during shared admission cannot dispatch paid Live or HTTP work',{timeout:5000},async t=>{
 for(const kind of ['live','http']){
  let active=true,finishAcquire,calls=0;
  const store={leaseMs:500,acquire:async()=>new Promise(r=>finishAcquire=r),release:async()=>{}};
  const f=await fixture(t,{controlStore:store,authenticate:async()=>active?loginGrant():null,responsesFetch:async()=>{calls++;return new Response('{}');}});
  const pending=kind==='live'?rejected(client(f.base)):fetch(f.base.replace('ws:','http:')+'/v1/responses/organization',{method:'POST',headers:{Authorization:`Bearer ${jwt}`,'Content-Type':'application/json'},body:JSON.stringify(syntheticBody)});
  await waitUntil(()=>finishAcquire);active=false;finishAcquire({id:'synthetic',expires:Date.now()+500});
  const result=await pending;assert.equal(kind==='live'?result:result.status,401);if(kind==='http')await result.text();assert.equal(f.dials,0);assert.equal(calls,0);
 }
});

test('same-JWT successful renewal supersedes an abort-sensitive old authority poll',{timeout:5000},async t=>{
 const {store}=controls(t);let count=0,polling=false;
 const f=await fixture(t,{controlStore:store,authenticate:async(_,signal)=>++count===3?new Promise((_,reject)=>{polling=true;signal.addEventListener('abort',()=>reject(Error('Old poll aborted')),{once:true});}):loginGrant()});
 const {ws,events}=await openControlled(f.base);await echo(ws,JSON.stringify(start));await waitUntil(()=>polling);
 ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:events[0].nonce,authorization:`Bearer ${jwt}`}));await waitUntil(()=>events.filter(e=>e.type==='gateway.auth.required').length===2);
 await new Promise(r=>setTimeout(r,20));assert.equal(ws.readyState,WebSocket.OPEN);assert.equal(f.dials,1);ws.close();
});

test('supported gateway startup rejects retired client voice before authentication, reservation or provider dial',async t=>{
 const f=await fixture(t,{testLegacyVoice:false,authenticate:()=>assert.fail('Retired voice authenticated')})
 assert.equal(await rejected(client(f.base)),410)
 assert.equal(f.dials,0)
})
