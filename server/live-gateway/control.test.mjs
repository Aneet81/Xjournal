import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {randomUUID} from 'node:crypto';
import {spawn} from 'node:child_process';
import {ControlStore} from './control-store.mjs';
const policy={leaseMs:1000,windowMs:10000,maxLive:1,maxHTTP:1,maxOwnerStarts:2,maxGlobalStarts:3,maxOwnerLiveMs:3000,maxGlobalLiveMs:4000};
function directory(t){const dir=fs.mkdtempSync(path.join(os.tmpdir(),'gateway-controls-'));fs.chmodSync(dir,0o700);t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));return path.join(dir,'control.sqlite');}
test('shared workers fence owners, retain uncertain attempts and survive reopen',async t=>{
 const file=directory(t),a=new ControlStore(file,policy),b=new ControlStore(file,policy);t.after(async()=>{await a.close();await b.close();});
 const id=randomUUID();assert(await a.acquire('synthetic-owner-A','live',id,1000));
 assert.equal(await b.acquire('synthetic-owner-B','live',randomUUID(),1000),null);
 assert.equal(await b.renew(id,'synthetic-owner-B',1000),null);
 assert(await b.acquire('synthetic-owner-A','live',id,1000)); // Replay is not another start.
 assert(await b.renew(id,'synthetic-owner-A',1000)); // Same reservation is not charged again.
 assert(await a.release(id,'synthetic-owner-A'));await a.close();
 const reopened=new ControlStore(file,policy);t.after(()=>reopened.close());
 const second=randomUUID();assert(await reopened.acquire('synthetic-owner-A','live',second,1000));await reopened.release(second,'synthetic-owner-A');
 assert.equal(await reopened.acquire('synthetic-owner-A','live',randomUUID(),1000),null);
 assert.equal(fs.statSync(file).mode&0o077,0);
 assert(!fs.readFileSync(file).includes(Buffer.from('synthetic-owner-A')));
});
test('revocation and expiry cross workers; budget survives release and clock rollback',async t=>{
 const file=directory(t),a=new ControlStore(file,policy),b=new ControlStore(file,policy);t.after(async()=>{await a.close();await b.close();});
 const id=randomUUID();assert(await a.acquire('A','live',id,1000));assert.equal(await b.check(id,'A',1001),true);
 await b.revoke('A');assert.equal(await a.check(id,'A',1002),false);assert.equal(await a.renew(id,'A',1002),null);assert.equal(await a.acquire('A','http',randomUUID(),1002),null);
 await b.revoke('A',false);assert.equal(await a.renew(id,'A',1002),null);
 assert(await a.acquire('A','live',randomUUID(),2001)); // Old lease expires, new epoch can enter.
 assert.equal(await b.acquire('B','live',randomUUID(),900),null); // Rollback cannot free current lease.
});
test('atomic shared policy applies across independent Node processes',async t=>{
 const file=directory(t),module=new URL('./control-store.mjs',import.meta.url).href;
 const code=`import {ControlStore} from ${JSON.stringify(module)};const s=new ControlStore(process.argv[1],JSON.parse(process.argv[2]));try{console.log(JSON.stringify(await s.acquire(process.argv[3],'live',process.argv[4],1000)));}finally{await s.close();}`;
 const launch=owner=>new Promise((resolve,reject)=>{const child=spawn(process.execPath,['--input-type=module','-e',code,file,JSON.stringify(policy),owner,randomUUID()],{env:{PATH:process.env.PATH}});let out='';child.stdout.on('data',d=>out+=d);child.on('error',reject);child.on('exit',n=>n===0?resolve(JSON.parse(out)):reject(Error('Child failed')));});
 const results=await Promise.all([launch('A'),launch('B')]);assert.equal(results.filter(Boolean).length,1);
});
test('policy mismatch and unavailable worker fail closed',async t=>{
 const file=directory(t),a=new ControlStore(file,policy);assert(await a.acquire('A','http',randomUUID(),1000));await a.close();
 const mismatch=new ControlStore(file,{...policy,maxLive:2});t.after(()=>mismatch.close());await assert.rejects(mismatch.acquire('B','live',randomUUID(),1000));
 await assert.rejects(a.acquire('B','live',randomUUID(),1000));
});

test('reserved voice-time and global attempt budgets cannot reset by release or clock rollback',async t=>{
 const file=directory(t),store=new ControlStore(file,{...policy,maxOwnerStarts:10,maxGlobalStarts:10,maxOwnerLiveMs:1500,maxGlobalLiveMs:2000});t.after(()=>store.close());
 const id=randomUUID();assert(await store.acquire('A','live',id,1000));assert(await store.renew(id,'A',1000));assert(await store.renew(id,'A',1400));
 assert.equal(await store.renew(id,'A',1800),null);await store.release(id,'A');assert.equal(await store.acquire('B','live',randomUUID(),2401),null);
 assert(await store.acquire('B','live',randomUUID(),10000));assert.equal(await store.acquire('C','http',randomUUID(),1000),null);
 const secondFile=path.join(path.dirname(file),'attempts.sqlite'),attempts=new ControlStore(secondFile,{...policy,maxGlobalStarts:1});t.after(()=>attempts.close());
 const one=randomUUID();assert(await attempts.acquire('A','http',one,1000));await attempts.release(one,'A');assert.equal(await attempts.acquire('B','http',randomUUID(),1000),null);
});

test('SQLite lock waits run off the Live event loop',async t=>{
 const {DatabaseSync}=await import('node:sqlite');const file=directory(t),store=new ControlStore(file,policy);t.after(()=>store.close());
 const first=randomUUID();assert(await store.acquire('A','http',first,1000));await store.release(first,'A');
 const locked=new DatabaseSync(file);locked.exec('BEGIN IMMEDIATE');let ticked=false;
 try{
  const pending=store.acquire('B','http',randomUUID(),1000);
  await new Promise(resolve=>setTimeout(()=>{ticked=true;locked.exec('COMMIT');resolve();},20));
  assert(ticked);assert(await pending);
 }finally{try{locked.exec('ROLLBACK');}catch{}locked.close();}
});

test('control store rejects insecure paths without modifying a symlink target',async t=>{
 for(const kind of ['directory','file','symlink']){
  const file=directory(t);if(kind==='directory')fs.chmodSync(path.dirname(file),0o755);
  if(kind==='file'){fs.writeFileSync(file,'synthetic',{mode:0o644});fs.chmodSync(file,0o644);}
  let target;if(kind==='symlink'){target=path.join(path.dirname(file),'target');fs.writeFileSync(target,'synthetic sentinel',{mode:0o600});fs.symlinkSync(target,file);}
  const store=new ControlStore(file,policy);try{await assert.rejects(store.acquire('A','live',randomUUID(),1000));if(target)assert.equal(fs.readFileSync(target,'utf8'),'synthetic sentinel');}finally{await store.close();}
 }
});
test('control-store close flushes queued release before reopen',async t=>{
 const {DatabaseSync}=await import('node:sqlite');const file=directory(t),store=new ControlStore(file,policy),id=randomUUID();assert(await store.acquire('A','live',id,1000));
 const locked=new DatabaseSync(file);locked.exec('BEGIN IMMEDIATE');let closed=false;
 const released=store.release(id,'A'),closing=store.close().then(()=>closed=true);
 await new Promise(r=>setTimeout(r,20));assert.equal(closed,false);locked.exec('COMMIT');locked.close();await released;await closing;
 const reopened=new ControlStore(file,policy);try{assert(await reopened.acquire('A','live',randomUUID(),1000));}finally{await reopened.close();}
});

test('unrelated existing table-only or view-only SQLite database is rejected byte-for-byte',async t=>{
 const {DatabaseSync}=await import('node:sqlite');
 for(const schema of ["CREATE TABLE unrelated(value TEXT);INSERT INTO unrelated VALUES('synthetic protected');","CREATE VIEW unrelated AS SELECT 'synthetic protected' AS value;"]){
  const file=directory(t),db=new DatabaseSync(file);db.exec(schema);db.close();fs.chmodSync(file,0o600);
  const original=fs.readFileSync(file),store=new ControlStore(file,policy);try{await assert.rejects(store.acquire('A','live',randomUUID(),1000));assert.deepEqual(fs.readFileSync(file),original);}finally{await store.close();}
 }
});
