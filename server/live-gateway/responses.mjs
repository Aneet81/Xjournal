import {randomUUID} from 'node:crypto';
import {identify} from './identity.mjs';
// Fixed Responses destination; no client-selected URL, credentials, tools or background jobs.
const policies={organization:{model:'gpt-6-luna',names:['full_session_journal'],output:65536},
 dayMemoryEvidence:{model:'gpt-4o-mini',names:['single_day_memory'],output:1800},
 reflection:{model:'gpt-6-luna',names:['journal_hwmt_batch','mirror_daily_finding'],output:8192},
 legacyOrganization:{model:'gpt-4o-mini',names:['journal_sections'],output:4000}};
export function validResponseRequest(body,operation) {
 const p=policies[operation];if(!p||!body||typeof body!=='object'||Array.isArray(body))return false;
 const allowed=new Set(['model','store','instructions','input','text','max_output_tokens','reasoning']);
 if(Object.keys(body).some(k=>!allowed.has(k))||body.model!==p.model||body.store!==false||typeof body.instructions!=='string'||!body.instructions.length)return false;
 if(typeof body.input!=='string')return false;
 const f=body.text?.format;
 if(!f||f.type!=='json_schema'||f.strict!==true||typeof f.schema!=='object'||!p.names.includes(f.name))return false;
 if(body.max_output_tokens!==undefined&&(!Number.isSafeInteger(body.max_output_tokens)||body.max_output_tokens<1||body.max_output_tokens>p.output))return false;
 if(body.reasoning!==undefined&&(Object.keys(body.reasoning).length!==1||body.reasoning.effort!=='low'))return false;
 return true;
}
export function responseHandler({authenticate,openAIKey,fetcher=fetch,maxBody=2*1024*1024,maxReply=4*1024*1024,timeoutMs=300000,maxRequests=4,controlStore}) {
 const active=new Set(),owners=new Set();let draining=false;
 const handler=async(req,res)=>{
  const reply=(status,data)=>{if(!res.destroyed&&!res.writableEnded){if(status===413||status===504)res.once('finish',()=>req.socket.destroy());res.writeHead(status,{'Content-Type':'application/json','Cache-Control':'no-store'});res.end(data??'{"error":{"message":"Request unavailable"}}');}};
  if(draining){reply(503);return;}
  const operation=req.url?.match(/^\/v1\/responses\/(organization|dayMemoryEvidence|reflection|legacyOrganization)$/)?.[1];
  if(!operation){reply(404);return;}
  if(req.method!=='POST'||req.headers.origin||req.headers['content-type']!=='application/json'||req.headers['content-encoding']||req.rawHeaders.filter((v,i)=>i%2===0&&v.toLowerCase()==='authorization').length!==1){reply(400);return;}
  if(active.size>=maxRequests){reply(429);return;}
  const controller=new AbortController();active.add(controller);
  let owner,grant,lease,acquiredLease,leaseTimer,leaseDeadline,reserved=false,finished=false;
  const timer=setTimeout(()=>controller.abort(),timeoutMs);timer.unref();
  const bounded=async promise=>{
   let abort;
   const deadline=new Promise((_,reject)=>{abort=()=>reject(Error('Cancelled'));controller.signal.addEventListener('abort',abort,{once:true});if(controller.signal.aborted)abort();});
   try{return await Promise.race([promise,deadline]);}finally{controller.signal.removeEventListener('abort',abort);}
  };
  const close=()=>{if(!res.writableEnded)controller.abort();};res.once('close',close);
  try {
   grant=await bounded(identify(authenticate,req.headers.authorization,controller.signal));owner=grant?.owner;
   if(!owner){reply(401);return;}if(controller.signal.aborted)return;
   if(owners.has(owner)){owner=null;reply(429);return;}owners.add(owner);reserved=true;
   const chunks=[];let size=0;
   const iterator=req[Symbol.asyncIterator]();
   while(true){const {done,value:chunk}=await bounded(iterator.next());if(done)break;size+=chunk.length;if(size>maxBody){req.resume();reply(413);return;}chunks.push(chunk);}
   const bytes=Buffer.concat(chunks);let body;try{body=JSON.parse(bytes);}catch{reply(400);return;}
   if(!validResponseRequest(body,operation)){reply(400);return;}
   if(controller.signal.aborted)return;
   const requestID=req.headers['x-client-request-id'];
   if(requestID!==undefined&&(typeof requestID!=='string'||!/^[0-9a-f-]{36}$/i.test(requestID))){reply(400);return;}
   const headers={Authorization:`Bearer ${openAIKey}`,'Content-Type':'application/json'};
   if(requestID)headers['X-Client-Request-Id']=requestID;
   if(controlStore){
    const acquiring=controlStore.acquire(owner,'http',randomUUID()).then(result=>{acquiredLease=result;if(finished&&result)void controlStore.release(result.id,owner).catch(()=>{});return result;});
    lease=await bounded(acquiring);if(!lease){reply(429);return;}
    if(controller.signal.aborted)return;
    const arm=()=>{clearTimeout(leaseDeadline);leaseDeadline=setTimeout(()=>controller.abort(),Math.max(1,Math.min(lease.expires,grant.expiresAt)-Date.now()));leaseDeadline.unref();};arm();
    let renewing=false;
    leaseTimer=setInterval(async()=>{if(renewing||controller.signal.aborted)return;renewing=true;
      try{if(grant.sessionID!==null){const current=await bounded(identify(authenticate,req.headers.authorization,controller.signal));if(finished||controller.signal.aborted)return;if(!current||current.owner!==owner||current.sessionID!==grant.sessionID){controller.abort();return;}}const next=await controlStore.renew(lease.id,owner);if(finished||controller.signal.aborted)return;if(!next)controller.abort();else{lease=next;arm();}}catch{if(!finished)controller.abort();}finally{renewing=false;}
    },Math.max(10,Math.floor(controlStore.leaseMs/2)));leaseTimer.unref();
    if(controller.signal.aborted)return;
   }
   if(grant.expiresAt<=Date.now()){reply(401);return;}
   if(grant.sessionID!==null){
    const checked=await bounded(identify(authenticate,req.headers.authorization,controller.signal));
    if(finished||controller.signal.aborted)return;
    if(!checked||checked.owner!==owner||checked.sessionID!==grant.sessionID){reply(401);return;}
   }
   if(grant.expiresAt<=Date.now()){reply(401);return;}
   // No retry: uncertain paid outcomes remain explicit client retry decisions.
   const upstream=await bounded(fetcher('https://api.openai.com/v1/responses',{method:'POST',headers,body:bytes,signal:controller.signal,redirect:'error'}));
   if(!upstream.ok){await bounded(upstream.body?.cancel());reply(upstream.status===429?429:502);return;}
   const parts=[];let total=0;
   const output=upstream.body[Symbol.asyncIterator]();
   while(true){const {done,value:part}=await bounded(output.next());if(done)break;total+=part.length;if(total>maxReply){controller.abort();reply(502);return;}parts.push(part);}
   if(grant.sessionID!==null){
    const current=await bounded(identify(authenticate,req.headers.authorization,controller.signal));
    if(!current||current.owner!==owner||current.sessionID!==grant.sessionID){reply(401);return;}
   }
   if(grant.expiresAt<=Date.now()){reply(401);return;}
   if(!controller.signal.aborted)reply(200,Buffer.concat(parts));
  }catch{reply(controller.signal.aborted?504:502);}
  finally{finished=true;clearTimeout(timer);clearTimeout(leaseDeadline);clearInterval(leaseTimer);if(lease??acquiredLease)void controlStore.release((lease??acquiredLease).id,owner).catch(()=>{});active.delete(controller);if(reserved)owners.delete(owner);res.off('close',close);}
 };
 handler.drain=()=>{draining=true;};
 handler.shutdown=()=>{draining=true;for(const controller of active)controller.abort();};
 return handler;
}
