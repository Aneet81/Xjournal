import {Worker} from 'node:worker_threads';
// SQLite runs off the Live event loop. All workers must use the SAME protected local file.
export class ControlStore {
 constructor(path,policy,{now=Date.now}={}){
  this.now=now;
  this.pending=new Map();this.next=0;this.leaseMs=policy.leaseMs;
  this.worker=new Worker(new URL('./control-worker.mjs',import.meta.url),{workerData:{path,policy},execArgv:[]});
  this.worker.on('message',({id,result,error})=>{const p=this.pending.get(id);if(!p)return;this.pending.delete(id);clearTimeout(p.timer);error?p.reject(Error('Control store unavailable')):p.resolve(result);});
  const failed=()=>{this.failed=true;for(const p of this.pending.values()){clearTimeout(p.timer);p.reject(Error('Control store unavailable'));}this.pending.clear();};
  this.fail=failed;this.worker.on('error',failed);this.worker.on('exit',failed);
 }
 call(method,args={}){if(this.failed||(this.closing&&method!=='flush'))return Promise.reject(Error('Control store unavailable'));const id=++this.next;return new Promise((resolve,reject)=>{const timer=setTimeout(()=>{this.fail();void this.worker.terminate();},2000);this.pending.set(id,{resolve,reject,timer});this.worker.postMessage({id,method,args});});}
 acquire(owner,kind,id,now=this.now()){return this.call('acquire',{owner,kind,id,now});}
 renew(id,owner,now=this.now()){return this.call('renew',{id,owner,now});}
 check(id,owner,now=this.now()){return this.call('check',{id,owner,now});}
 release(id,owner){return this.call('release',{id,owner});}
 revoke(owner,blocked=true){return this.call('revoke',{owner,blocked});}
 close(){if(this.closePromise)return this.closePromise;this.closing=true;this.closePromise=(async()=>{try{await this.call('flush');}catch{}finally{await this.worker.terminate();}})();return this.closePromise;}
}
