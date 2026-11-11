import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import http from 'node:http';
import WebSocket,{WebSocketServer} from 'ws';
import {createLiveGateway,validEvent} from './gateway.mjs';
import {ownerAuthenticator} from './auth.mjs';
const jwt='synthetic.client.jwt',key='synthetic-server-provider-secret';
const owner='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const start={type:'session.start',event_id:'start-original',session:{model:'gpt-live-1',store:false,instructions:'Synthetic guide.',input:[],audio:{format:{type:'audio/pcm',rate:24000},output:{voice:'meridian'}},delegation:{type:'client',acknowledgement_delay_ms:800}}};
async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return `ws://127.0.0.1:${server.address().port}`;}
async function fixture(t,options={}){
  const provider=http.createServer(),wss=new WebSocketServer({server:provider});const url=await listen(provider);
  const received=[],headers=[],connections=[],upstreams=[];
  wss.on('connection',(socket,request)=>{headers.push(request.headers);connections.push(socket);socket.on('message',data=>{received.push(data.toString());socket.send(data.toString());});});
  let dials=0;
  const gateway=createLiveGateway({authenticate:async auth=>auth===`Bearer ${jwt}`?owner:null,openAIKey:key,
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
  calls.push([url.href,init]);return new Response(JSON.stringify(url.pathname.endsWith('/user')?{id:owner,email_confirmed_at:confirmed?'2026-01-01':null,user_metadata:{admin:true}}:allowed),{status:200});
 }});
 assert.equal(await authenticate(`Bearer ${jwt}`),owner);assert.equal(calls.length,2);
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
   if(url.pathname.endsWith('/user'))return new Response(JSON.stringify({id:owner,email_confirmed_at:condition==='unconfirmed'?null:'2026-01-01'}),{status:condition==='expired'?401:200});
   return new Response('false',{status:200});
  }});
  const f=await fixture(t,{authenticate});assert.equal(await rejected(client(f.base)),401);assert.equal(f.dials,0);
  assert.equal(calls.length,condition==='nonowner'?2:1);
 }
});
