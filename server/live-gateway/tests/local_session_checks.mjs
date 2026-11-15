import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import http from 'node:http';
import {once} from 'node:events';
import WebSocket,{WebSocketServer} from 'ws';
import {ownerAuthenticator} from '../auth.mjs';
import {createLiveGateway} from '../gateway.mjs';
import {ControlStore} from '../control-store.mjs';
const f=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));
const root=fs.realpathSync(f.root);assert(root.startsWith(fs.realpathSync('/tmp')+'/journal-gateway-auth-sql-'));assert.equal(fs.realpathSync(path.dirname(process.argv[2])),root);assert(fs.existsSync(root+'/.journal-disposable-test'));assert.equal(fs.statSync(root).mode&0o077,0);
for(const value of [f.auth,f.rest])assert.equal(new URL(value).hostname,'127.0.0.1');
const owner=f.users[0],other=f.users[1];let checks=0;
const pass=name=>{checks++;console.log('PASS '+name);};
async function request(base,path,token,body={},method='POST'){
 const r=await fetch(base+path,{method,headers:{'Content-Type':'application/json',...(token?{Authorization:`Bearer ${token}`}:{})},...(method==='GET'?{}:{body:JSON.stringify(body)})});
 let data;try{data=await r.json();}catch{}return {status:r.status,data};
}
const rpc=token=>request(f.rest,'/rpc/journal_gateway_access',token);
async function login(user=owner){const r=await request(f.auth,'/token?grant_type=password','', {email:user.email,password:f.password});assert.equal(r.status,200);return r.data;}
function claims(token){return JSON.parse(Buffer.from(token.split('.')[1],'base64url'));}
function signed(value){const header=Buffer.from(JSON.stringify({alg:'HS256',typ:'JWT'})).toString('base64url'),payload=Buffer.from(JSON.stringify(value)).toString('base64url'),body=header+'.'+payload;return body+'.'+createHmac('sha256',f.jwtSecret).update(body).digest('base64url');}
const initial=owner.session,initialID=claims(initial.access_token).session_id;
let r=await rpc(initial.access_token);assert.equal(r.status,200);assert.equal(r.data.owner,owner.id);assert.equal(r.data.sessionID,initialID);pass('actual PostgreSQL/Auth owner grant');
r=await rpc(other.session.access_token);assert.equal(r.status,200);assert.equal(r.data,null);pass('other authenticated owner denied');
r=await rpc('');assert([401,403].includes(r.status));pass('anonymous RPC execution denied');
for(const value of [{...claims(initial.access_token),session_id:claims(other.session.access_token).session_id},{...claims(initial.access_token),session_id:'bad'},Object.fromEntries(Object.entries(claims(initial.access_token)).filter(([k])=>k!=='session_id'))]){r=await rpc(signed(value));assert.equal(r.status,200);assert.equal(r.data,null);}pass('cross-owner and malformed/missing login claims denied');
r=await rpc(signed({...claims(initial.access_token),exp:Math.floor(Date.now()/1000)-3600}));assert.equal(r.status,401);pass('PostgREST rejects long-expired signed access token');
r=await rpc(signed({...claims(initial.access_token),exp:Math.floor(Date.now()/1000)-1}));assert([200,401].includes(r.status));if(r.status===200)assert.equal(r.data,null);pass('SQL denies expired authority even within verifier clock tolerance');
const refresh=await request(f.auth,'/token?grant_type=refresh_token','',{refresh_token:initial.refresh_token});assert.equal(refresh.status,200);assert.equal(claims(refresh.data.access_token).session_id,initialID);pass('real Auth token refresh retains original login identity');
const second=await login();assert.notEqual(claims(second.access_token).session_id,initialID);
r=await request(f.auth,'/logout?scope=global',refresh.data.access_token);assert([200,204].includes(r.status));
for(const token of [refresh.data.access_token,second.access_token]){r=await rpc(token);assert.equal(r.status,200);assert.equal(r.data,null);}pass('real global logout removes both session grants while tokens remain cryptographically valid');
const reentered=await login();r=await rpc(reentered.access_token);assert.equal(r.data.owner,owner.id);assert.notEqual(r.data.sessionID,initialID);pass('fresh sign-in works after global logout with a distinct login ID');
// Exercise actual production Auth adapter against local services only; logical project URL is mapped,
// never resolved or requested externally. Provider is a separate loopback echo fixture.
const authenticate=ownerAuthenticator({supabaseURL:'https://fixture.supabase.co',publishableKey:'sb_publishable_synthetic',fetcher:async(url,options)=>{
 assert.equal(url.origin,'https://fixture.supabase.co');
 const target=url.pathname==='/auth/v1/user'?f.auth+'/user':url.pathname.startsWith('/rest/v1/rpc/')?f.rest+url.pathname.slice('/rest/v1'.length):null;assert(target);return fetch(target,options);
}});
async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return `http://127.0.0.1:${server.address().port}`;}
const provider=http.createServer(),providerURL=await listen(provider),wss=new WebSocketServer({server:provider});
let dials=0,finishProvider,providerEntered=false;
wss.on('connection',ws=>ws.on('message',d=>ws.send(d.toString())));
const dir=f.root+'/controls';fs.mkdirSync(dir,{mode:0o700});const store=new ControlStore(dir+'/state.sqlite',{leaseMs:1000,windowMs:60000,maxLive:1,maxHTTP:1,maxOwnerStarts:30,maxGlobalStarts:40,maxOwnerLiveMs:60000,maxGlobalLiveMs:60000});
const gateway=createLiveGateway({authenticate,openAIKey:'synthetic-never-used',controlStore:store,shutdownMs:50,connectUpstream:()=>{dials++;return new WebSocket(providerURL.replace('http:','ws:'));},responsesFetch:async()=>{providerEntered=true;return new Promise(r=>finishProvider=r);}});
const gatewayURL=await listen(gateway.server);
const start={type:'session.start',session:{model:'gpt-live-1',store:false,delegation:{type:'client'},audio:{format:{type:'audio/pcm',rate:24000},output:{voice:'meridian'}}}};
async function until(ready){const deadline=Date.now()+5000;while(!ready()&&Date.now()<deadline)await new Promise(r=>setTimeout(r,5));assert(ready());}
async function open(token){const events=[],ws=new WebSocket(gatewayURL.replace('http:','ws:')+'/v1/live/sessions',{headers:{Authorization:`Bearer ${token}`}});ws.on('error',()=>{});ws.on('message',d=>events.push(JSON.parse(d)));await once(ws,'open');await until(()=>events.some(e=>e.type==='gateway.auth.required'));return {ws,events};}
try{
 const active=await open(reentered.access_token);active.ws.send(JSON.stringify(start));const closed=once(active.ws,'close');
 r=await request(f.auth,'/logout?scope=local',reentered.access_token);assert([200,204].includes(r.status));await closed;assert.equal(dials,1);pass('actual logout closes an existing gateway Live call');
 const fresh=await login();const restarted=await open(fresh.access_token);restarted.ws.send(JSON.stringify(start));const next=await login();const ended=once(restarted.ws,'close');
 restarted.ws.send(JSON.stringify({type:'gateway.auth.renew',nonce:restarted.events[0].nonce,authorization:`Bearer ${next.access_token}`}));await ended;assert.equal(dials,2);pass('same-owner different real login cannot renew an older call');
 const body={model:'gpt-6-luna',store:false,instructions:'Synthetic only',input:'User: I watered a plant.',text:{format:{type:'json_schema',name:'full_session_journal',strict:true,schema:{type:'object'}}}};
 const pending=request(gatewayURL,'/v1/responses/organization',next.access_token,body);await until(()=>providerEntered);
 r=await request(f.auth,'/admin/users/'+owner.id,f.adminToken,{ban_duration:'1h'},'PUT');assert.equal(r.status,200);
 r=await rpc(next.access_token);assert.equal(r.status,200);assert.equal(r.data,null);
 finishProvider(new Response('{"status":"completed","output":"synthetic result withheld"}'));const withheld=await pending;assert.equal(withheld.status,401);pass('actual ban denies RPC and withholds in-flight AI result');
 r=await request(f.auth,'/admin/users/'+owner.id,f.adminToken,{ban_duration:'none'},'PUT');assert.equal(r.status,200);const unbanned=await login();r=await rpc(unbanned.access_token);assert.equal(r.data.owner,owner.id);pass('unban/new sign-in restores eligible access');
 r=await request(f.auth,'/admin/users/'+owner.id,f.adminToken,{should_soft_delete:true},'DELETE');assert.equal(r.status,200);r=await rpc(unbanned.access_token);assert.equal(r.status,200);assert.equal(r.data,null);pass('actual soft deletion denies old session grant');
}finally{await gateway.shutdown();await store.close();for(const ws of wss.clients)ws.terminate();await new Promise(r=>wss.close(r));await new Promise(r=>provider.close(r));}
console.log(`PASS ${checks} real local lifecycle checks`);
