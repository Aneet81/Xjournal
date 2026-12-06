import test from 'node:test'
import assert from 'node:assert/strict'
import {parseIdentity,resume} from './pilot_primary_pause.mjs'
const stat=state=>'88 (node) '+[state,...Array(18).fill('0'),'1234'].join(' ')
const cmd='node\0/app/server/live-gateway/journal-service-start.mjs\0'
test('Linux identity requires exact worker, same uid, starttime and excludes PID1',()=>{
 assert.deepEqual(parseIdentity(88,stat('S'),cmd,'Uid:\t501\t501',501,'/app/server/live-gateway'),{pid:88,start:'1234',state:'S'})
 for(const args of [[1,stat('S'),cmd,'Uid:\t501',501],[88,stat('S'),'node\0other.mjs\0','Uid:\t501',501],[88,stat('S'),cmd,'Uid:\t502',501],[88,'broken',cmd,'Uid:\t501',501]])assert.throws(()=>parseIdentity(...args,'/app/server/live-gateway'))
})
test('resume cannot signal PID1 or a reused process identity',async()=>{
 let signals=0
 const signal=()=>signals++
 assert.equal(await resume({pid:1,start:'1234'},{signal,read:async()=>assert.fail('PID1 read')}),false)
 assert.equal(await resume({pid:88,start:'1234'},{signal,read:async()=>({pid:88,start:'9999'})}),false)
 assert.equal(signals,0)
 assert.equal(await resume({pid:88,start:'1234'},{signal:(pid,s)=>{assert.equal(pid,88);assert.equal(s,'SIGCONT');signals++},read:async()=>({pid:88,start:'1234'})}),true)
 assert.equal(signals,1)
})
import {guard,guardReady} from './pilot_primary_pause.mjs'
import {mkdtemp,readFile,rm} from 'node:fs/promises'
test('guard acknowledgement must match process and retain85 seconds before suspension',()=>{
 const b={pid:88,start:'1234',resumeAt:90000,armedAt:0}
 assert.equal(guardReady(b,b,b,0),true)
 assert.equal(guardReady(b,b,b,6000),false)
 assert.equal(guardReady(b,{...b,start:'wrong'},b,0),false)
 assert.equal(guardReady(b,b,{...b,start:'wrong'},0),false)
})
test('guard acknowledges before waiting and resumes only at its bounded deadline',async()=>{
 const directory=await mkdtemp('/tmp/stage-four-resume-'),binding={pid:88,start:'1234',resumeAt:90000};let time=0,signals=0
 try{
  await guard(binding,directory,{read:async()=>binding,now:()=>time,sleep:async ms=>{assert.equal(ms,90000);assert.equal(JSON.parse(await readFile(directory+'/armed.json')).resumeAt,90000);assert.equal(signals,0);time+=ms},signal:(pid,s)=>{assert.equal(pid,88);assert.equal(s,'SIGCONT');signals++}})
  assert.equal(signals,1);assert.equal(JSON.parse(await readFile(directory+'/resumed.json')).resumed,true)
 }finally{await rm(directory,{recursive:true})}
})
test('guard refuses excessive/expired windows and changed process identities',async()=>{
 for(const resumeAt of [0,90001])await assert.rejects(guard({pid:88,start:'1234',resumeAt},'/tmp/stage-four-resume-test',{now:()=>0,read:async()=>assert.fail('Invalid window read')}))
 await assert.rejects(guard({pid:88,start:'1234',resumeAt:90000},'/tmp/stage-four-resume-test',{now:()=>0,read:async()=>({pid:88,start:'reused'})}))
})
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {pathToFileURL} from 'node:url'
import {resolve} from 'node:path'
test('detached empty-environment resume guard survives the arming parent exit',{timeout:6000},async()=>{
 const directory=await mkdtemp('/tmp/stage-four-resume-')
 const target=spawn(process.execPath,['-e','setInterval(()=>{},1000)'],{stdio:'ignore'})
 await once(target,'spawn')
 try{
  const source=`import {guard} from ${JSON.stringify(pathToFileURL(resolve('scripts/pilot_primary_pause.mjs')).href)};const binding={pid:${target.pid},start:'synthetic-local-child',resumeAt:Date.now()+1500};await guard(binding,${JSON.stringify(directory)},{read:async pid=>({pid,start:'synthetic-local-child'})});`
  const parentSource=`const {spawn}=require('node:child_process');const child=spawn(process.execPath,['--input-type=module','-e',${JSON.stringify(source)}],{detached:true,env:{},stdio:'ignore'});child.unref();`
  const parent=spawn(process.execPath,['-e',parentSource],{stdio:'ignore'})
  const [exit]=await once(parent,'exit');assert.equal(exit,0)
  let armed
  for(let i=0;i<50;i++){try{armed=JSON.parse(await readFile(directory+'/armed.json'));break}catch{await new Promise(r=>setTimeout(r,20))}}
  assert.equal(armed.pid,target.pid);assert.ok(armed.resumeAt-Date.now()>200)
  process.kill(target.pid,'SIGSTOP')
  let resumed
  for(let i=0;i<125;i++){try{resumed=JSON.parse(await readFile(directory+'/resumed.json'));break}catch{await new Promise(r=>setTimeout(r,20))}}
  assert.equal(resumed.resumed,true);assert.ok(resumed.at>=armed.resumeAt)
 }finally{try{process.kill(target.pid,'SIGCONT');target.kill('SIGKILL')}catch{};await rm(directory,{recursive:true})}
})

test('entrypoint identity rejects incidental filename arguments and wrong directory/path',()=>{
 for(const [argv,cwd] of [['node\0other.mjs\0journal-service-start.mjs\0','/app/server/live-gateway'],['node\0/other/journal-service-start.mjs\0','/app/server/live-gateway'],['node\0journal-service-start.mjs\0','/other']])assert.throws(()=>parseIdentity(88,stat('S'),argv,'Uid:\t501',501,cwd))
 assert.equal(parseIdentity(88,stat('S'),'node\0journal-service-start.mjs\0','Uid:\t501',501,'/app/server/live-gateway').pid,88)
})
