import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,copyFile,writeFile,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {guard} from './pilot_primary_pause.mjs'

async function fixture(t,source,overrides={}){
 const directory=await realpath(await mkdtemp(join(tmpdir(),'stage-four-parent-')))
 await copyFile(resolve('server/live-gateway/pilot-worker-parent.mjs'),join(directory,'pilot-worker-parent.mjs'))
 await writeFile(join(directory,'journal-service-start.mjs'),source)
 const parent=spawn(process.execPath,[join(directory,'pilot-worker-parent.mjs')],{
  env:{JOURNAL_SERVICE_KIND:'supervisor',JOURNAL_RESPONSES_PILOT:'{}',SYNTHETIC_LIMIT:'180',...overrides},stdio:['ignore','pipe','pipe']
 })
 let output='',errors='',worker
 parent.stdout.on('data',b=>{output+=b.toString();try{worker=JSON.parse(output.split('\n')[0])}catch{}})
 parent.stderr.on('data',b=>{errors+=b.toString()})
 const closed=once(parent,'close')
 t.after(async()=>{
  if(parent.exitCode===null&&parent.signalCode===null){
   if(worker?.pid){try{process.kill(worker.pid,'SIGCONT');process.kill(worker.pid,'SIGKILL')}catch{}}
   parent.kill('SIGKILL');await closed
  }
  await rm(directory,{recursive:true,force:true})
 })
 return {parent,closed,directory,output:()=>output,errors:()=>errors,async ready(){
  for(let i=0;i<100;i++){
   if(worker)return worker
   if(parent.exitCode!==null||parent.signalCode!==null)throw Error('Fixture exited before ready')
   await new Promise(r=>setTimeout(r,10))
  }
  throw Error('Fixture startup timed out')
 }}
}
const ready=`console.log(JSON.stringify({pid:process.pid,parent:process.ppid,cwd:process.cwd(),limit:process.env.SYNTHETIC_LIMIT}));`

test('pilot parent refuses absent selection or watchdog role',{timeout:5000},async t=>{
 for(const overrides of [{JOURNAL_RESPONSES_PILOT:''},{JOURNAL_SERVICE_KIND:'watchdog'}]){
  const f=await fixture(t,ready,overrides)
  assert.deepEqual(await f.closed,[1,null]);assert.equal(f.output(),'')
  assert.match(f.errors(),/requires an isolated supervisor selection/)
 }
})
test('one unchanged worker inherits environment and directory; normal exit is retained',{timeout:5000},async t=>{
 const f=await fixture(t,ready+'setTimeout(()=>process.exit(7),50)')
 const worker=await f.ready();assert.equal(worker.parent,f.parent.pid);assert.equal(worker.cwd,f.directory);assert.equal(worker.limit,'180')
 assert.deepEqual(await f.closed,[7,null]);assert.equal(f.output().trim().split('\n').length,1)
})
for(const signal of ['SIGTERM','SIGINT'])test('forwards '+signal+' and waits for child cleanup',{timeout:5000},async t=>{
 const f=await fixture(t,`process.on('${signal}',()=>{console.log('cleanup');setTimeout(()=>process.exit(0),150)});`+ready+'setInterval(()=>{},1000)')
 await f.ready();const started=Date.now();f.parent.kill(signal)
 assert.deepEqual(await f.closed,[0,null]);assert.ok(Date.now()-started>=130);assert.match(f.output(),/cleanup/)
})
test('child crash exits parent without restarting worker',{timeout:5000},async t=>{
 const f=await fixture(t,ready+'setInterval(()=>{},1000)');const worker=await f.ready()
 process.kill(worker.pid,'SIGKILL');assert.deepEqual(await f.closed,[137,null]);assert.equal(f.output().trim().split('\n').length,1)
})
test('child startup failure exits parent instead of keeping an unhealthy host alive',{timeout:5000},async t=>{
 const f=await fixture(t,"throw Error('synthetic startup failure')")
 assert.deepEqual(await f.closed,[1,null]);assert.equal(f.output(),'');assert.match(f.errors(),/synthetic startup failure/)
})
test('parent survives paused worker, then forwards shutdown after resume',{timeout:5000},async t=>{
 const f=await fixture(t,"process.on('SIGTERM',()=>process.exit(0));"+ready+'setInterval(()=>{},1000)');const worker=await f.ready()
 process.kill(worker.pid,'SIGSTOP');await new Promise(r=>setTimeout(r,150))
 assert.equal(f.parent.exitCode,null);assert.equal(f.parent.signalCode,null);process.kill(worker.pid,0)
 process.kill(worker.pid,'SIGCONT');f.parent.kill('SIGTERM');assert.deepEqual(await f.closed,[0,null])
})
test('shutdown while child is stopped waits for independent guarded resume and cleanup',{timeout:5000},async t=>{
 const f=await fixture(t,"process.on('SIGTERM',()=>{console.log('cleanup');setTimeout(()=>process.exit(0),100)});"+ready+'setInterval(()=>{},1000)')
 const worker=await f.ready(),directory=await mkdtemp('/tmp/stage-four-resume-')
 t.after(()=>rm(directory,{recursive:true,force:true}))
 const binding={pid:worker.pid,start:'synthetic-local-child',resumeAt:Date.now()+250}
 const resume=guard(binding,directory,{read:async pid=>({pid,start:binding.start})})
 process.kill(worker.pid,'SIGSTOP');f.parent.kill('SIGTERM')
 await new Promise(r=>setTimeout(r,100));assert.equal(f.parent.exitCode,null);assert.doesNotMatch(f.output(),/cleanup/)
 await resume;assert.deepEqual(await f.closed,[0,null]);assert.match(f.output(),/cleanup/)
})
