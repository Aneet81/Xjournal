import {randomUUID} from 'node:crypto';
// These gateway-only frames are consumed here, never forwarded to the provider or journal.
export function renewableAccess({owner,lease,store,authenticate,send,deny}) {
 let stopped=false,busy=false,nonce,expires=lease.expires,expiryTimer,controller;
 const stop=()=>{stopped=true;clearTimeout(expiryTimer);clearInterval(poll);controller?.abort();};
 const reject=()=>{if(stopped)return;stop();deny();};
 const challenge=()=>{
  clearTimeout(expiryTimer);expiryTimer=setTimeout(reject,Math.max(1,expires-Date.now()));expiryTimer.unref();
  nonce=randomUUID();send({type:'gateway.auth.required',nonce,renewAfterMs:Math.max(1,Math.floor((expires-Date.now())/2))});
 };
 let checking=false;
 const poll=setInterval(async()=>{
  if(stopped||checking)return;checking=true;
  try{if(!await store.check(lease.id,owner))reject();}catch{reject();}finally{checking=false;}
 },Math.max(10,Math.min(5000,Math.floor(store.leaseMs/4))));poll.unref();
 challenge();
 return {stop,valid:()=>!stopped&&Date.now()<expires,consume(bytes){
  let event;try{event=JSON.parse(bytes);}catch{return false;}
  if(typeof event?.type!=='string'||!event.type.startsWith('gateway.'))return false;
  if(stopped)return true;
  if(event.type!=='gateway.auth.renew'||event.nonce!==nonce||typeof event.authorization!=='string'||event.authorization.length>16384){reject();return true;}
  if(busy)return true;busy=true;
  void(async()=>{
   controller=new AbortController();let abort;
   const cancelled=new Promise((_,reject)=>{abort=()=>reject(Error('Cancelled'));controller.signal.addEventListener('abort',abort,{once:true});});
   try{
    const verified=await Promise.race([authenticate(event.authorization,controller.signal),cancelled]);
    if(stopped)return;
    if(verified!==owner){reject();return;}
    const renewed=await store.renew(lease.id,owner);
    if(stopped)return;
    if(!renewed){reject();return;}
    expires=renewed.expires;challenge();
   }catch{reject();}finally{controller?.signal.removeEventListener('abort',abort);busy=false;}
  })();return true;
 }};
}
