import {parentPort,workerData} from 'node:worker_threads';
import {DatabaseSync} from 'node:sqlite';
import {createHash} from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
const {policy:p,path:file}=workerData;
const keys=['leaseMs','windowMs','maxLive','maxHTTP','maxOwnerStarts','maxGlobalStarts','maxOwnerLiveMs','maxGlobalLiveMs'];
if(!p||Object.keys(p).sort().join()!==keys.sort().join()||!keys.every(k=>Number.isSafeInteger(p[k])&&p[k]>0)||p.leaseMs>p.windowMs||p.leaseMs>300000||p.windowMs>31*86400000)throw Error('Invalid policy');
if(!path.isAbsolute(file))throw Error('Protected absolute file required');
// Require an operator/test-created private directory; reject symlinks and permissive files.
const dir=fs.lstatSync(path.dirname(file));if(!dir.isDirectory()||dir.isSymbolicLink()||(dir.mode&0o077))throw Error('Private directory required');
const fd=fs.openSync(file,fs.constants.O_CREAT|fs.constants.O_RDWR|fs.constants.O_NOFOLLOW,0o600);
const stat=fs.fstatSync(fd);fs.closeSync(fd);if(!stat.isFile()||(stat.mode&0o077))throw Error('Private file required');
const db=new DatabaseSync(file);db.exec('PRAGMA foreign_keys=ON; PRAGMA busy_timeout=1000;');
db.exec('BEGIN IMMEDIATE');
try {
 const application=db.prepare('PRAGMA application_id').get().application_id;
 const objects=db.prepare('SELECT COUNT(*) AS n FROM sqlite_master').get().n;
 if(application!==0x4a564743&&(application!==0||objects!==0))throw Error('Unrelated database');
 db.exec('PRAGMA application_id=1247168323;');
db.exec(`CREATE TABLE IF NOT EXISTS control_settings(id INTEGER PRIMARY KEY CHECK(id=1),policy TEXT NOT NULL,clock INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS control_owners(owner TEXT PRIMARY KEY,epoch INTEGER NOT NULL,blocked INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS control_leases(id TEXT PRIMARY KEY,owner TEXT NOT NULL REFERENCES control_owners(owner),kind TEXT NOT NULL,epoch INTEGER NOT NULL,expires INTEGER NOT NULL,charged INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS control_usage(owner TEXT NOT NULL REFERENCES control_owners(owner),window INTEGER NOT NULL,starts INTEGER NOT NULL,live_ms INTEGER NOT NULL,PRIMARY KEY(owner,window));`);
const serialized=JSON.stringify(Object.fromEntries(keys.map(k=>[k,p[k]])));
const existing=db.prepare('SELECT policy FROM control_settings WHERE id=1').get();
if(existing&&existing.policy!==serialized)throw Error('Policy mismatch');
db.prepare('INSERT OR IGNORE INTO control_settings VALUES(1,?,0)').run(serialized);
if(db.prepare('SELECT policy FROM control_settings WHERE id=1').get().policy!==serialized)throw Error('Policy mismatch');
 db.exec('COMMIT');
}catch(error){try{db.exec('ROLLBACK');}catch{}throw error;}
const hash=owner=>{if(typeof owner!=='string'||!owner.length||owner.length>128)throw Error('Invalid owner');return createHash('sha256').update(owner).digest('hex');};
function run(method,a){
 if(method==='flush')return true;
 const owner=hash(a.owner);
 if(method==='release')return db.prepare('DELETE FROM control_leases WHERE id=? AND owner=?').run(a.id,owner).changes===1;
 if(method==='revoke'){
  db.prepare('INSERT OR IGNORE INTO control_owners VALUES(?,0,0)').run(owner);
  db.prepare('UPDATE control_owners SET epoch=epoch+1,blocked=? WHERE owner=?').run(a.blocked?1:0,owner);return true;
 }
 if(!Number.isSafeInteger(a.now)||a.now<0)throw Error('Invalid clock');
 const previous=db.prepare('SELECT clock FROM control_settings WHERE id=1').get().clock;
 if(a.now<previous-1000)return null; // Large clock rollback fails closed instead of granting free time.
 const now=Math.max(a.now,previous);
 db.prepare('UPDATE control_settings SET clock=? WHERE id=1').run(now);
 db.prepare('DELETE FROM control_leases WHERE expires<=?').run(now);
 db.prepare('INSERT OR IGNORE INTO control_owners VALUES(?,0,0)').run(owner);
 const state=db.prepare('SELECT epoch,blocked FROM control_owners WHERE owner=?').get(owner);
 if(state.blocked)return method==='check'?false:null;
 const lease=db.prepare('SELECT * FROM control_leases WHERE id=?').get(a.id);
 if(method==='check')return !!lease&&lease.owner===owner&&lease.epoch===state.epoch;
 if(lease&&(lease.owner!==owner||lease.epoch!==state.epoch))return null;
 if(method==='renew'&&!lease)return null;
 if(method==='acquire'&&lease)return lease.kind===a.kind?{id:lease.id,expires:lease.expires}:null;
 if(method==='acquire'){
  if(!['live','http'].includes(a.kind)||typeof a.id!=='string'||!/^[0-9a-f-]{36}$/i.test(a.id))throw Error('Invalid lease');
  const counts=db.prepare('SELECT COUNT(*) AS n FROM control_leases WHERE kind=?').get(a.kind).n;
  const own=db.prepare('SELECT COUNT(*) AS n FROM control_leases WHERE owner=? AND kind=?').get(owner,a.kind).n;
  if(counts>=(a.kind==='live'?p.maxLive:p.maxHTTP)||own>=1)return null;
 }
 const expires=now+p.leaseMs,kind=lease?.kind??a.kind;
 const charge=kind==='live'?Math.max(0,expires-(lease?.charged??now)):0;
 const window=Math.floor(now/p.windowMs);db.prepare('DELETE FROM control_usage WHERE window<?').run(window-2);
 const start=method==='acquire'?1:0;
 const own=db.prepare('SELECT starts,live_ms FROM control_usage WHERE owner=? AND window=?').get(owner,window)??{starts:0,live_ms:0};
 const total=db.prepare('SELECT COALESCE(SUM(starts),0) AS starts,COALESCE(SUM(live_ms),0) AS live_ms FROM control_usage WHERE window=?').get(window);
 if(own.starts+start>p.maxOwnerStarts||total.starts+start>p.maxGlobalStarts||own.live_ms+charge>p.maxOwnerLiveMs||total.live_ms+charge>p.maxGlobalLiveMs)return null;
 db.prepare('INSERT INTO control_usage VALUES(?,?,?,?) ON CONFLICT(owner,window) DO UPDATE SET starts=starts+excluded.starts,live_ms=live_ms+excluded.live_ms').run(owner,window,start,charge);
 db.prepare('INSERT INTO control_leases VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET expires=excluded.expires,charged=excluded.charged').run(a.id,owner,kind,state.epoch,expires,expires);
 return {id:a.id,expires};
}
parentPort.on('message',({id,method,args})=>{
 try{db.exec('BEGIN IMMEDIATE');const result=run(method,args);db.exec('COMMIT');parentPort.postMessage({id,result});}
 catch{try{db.exec('ROLLBACK');}catch{}parentPort.postMessage({id,error:true});}
});
