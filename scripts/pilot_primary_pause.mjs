// Operator-only stage-four fault helper. Not imported/copied by the app or server image.
import {readFile,writeFile,open,mkdtemp,readlink} from 'node:fs/promises'
import {spawn} from 'node:child_process'
import {join,basename} from 'node:path'
import {fileURLToPath} from 'node:url'
export function parseIdentity(pid,stat,cmdline,status,uid,cwd){
 if(!Number.isInteger(pid)||pid<=1)throw Error('Unsafe process')
 const end=stat.lastIndexOf(')'),parts=stat.slice(end+2).trim().split(/\s+/)
 const argv=cmdline.split('\0').filter(Boolean)
 if(end<0||!/^\d+$/.test(parts[19]??'')||basename(argv[0]??'')!=='node'||
  cwd!=='/app/server/live-gateway'||!['journal-service-start.mjs','/app/server/live-gateway/journal-service-start.mjs'].includes(argv[1])||
  Number(status.match(/^Uid:\s+(\d+)/m)?.[1])!==uid)throw Error('Wrong process identity')
 return {pid,start:parts[19],state:parts[0]}
}
export async function identity(pid){
 const [stat,cmd,status,cwd]=await Promise.all([...['stat','cmdline','status'].map(n=>readFile(`/proc/${pid}/${n}`,'utf8')),readlink(`/proc/${pid}/cwd`)])
 return parseIdentity(pid,stat,cmd,status,process.getuid(),cwd)
}
export function same(a,b){return a.pid===b.pid&&a.start===b.start}
export async function resume(binding,{read=identity,signal=process.kill}={}){
 if(binding.pid<=1||!same(binding,await read(binding.pid)))return false
 signal(binding.pid,'SIGCONT');return true
}
const pause=ms=>new Promise(r=>setTimeout(r,ms))
export async function guard(binding,directory,{read=identity,now=Date.now,sleep=pause,signal=process.kill}={}){
 const remaining=binding.resumeAt-now()
 if(!Number.isFinite(remaining)||remaining<=0||remaining>90000||!directory.startsWith('/tmp/stage-four-resume-'))throw Error('Invalid guard')
 if(!same(binding,await read(binding.pid)))throw Error('Process changed')
 await writeFile(join(directory,'armed.json'),JSON.stringify({pid:binding.pid,start:binding.start,armedAt:now(),resumeAt:binding.resumeAt}),{flag:'wx',mode:0o600})
 await sleep(Math.max(0,binding.resumeAt-now()))
 let resumed=false
 try{resumed=await resume(binding,{read,signal})}catch{}
 await writeFile(join(directory,'resumed.json'),JSON.stringify({at:now(),resumed}),{flag:'wx',mode:0o600})
}
export function guardReady(binding,ack,current,now){return !!ack&&Number.isFinite(ack.armedAt)&&now>=ack.armedAt&&now-ack.armedAt<=5000&&same(binding,ack)&&ack.resumeAt===binding.resumeAt&&binding.resumeAt-now>=85000&&same(binding,current)}
export async function arm(pid){
 if(process.platform!=='linux'||process.env.JOURNAL_SERVICE_KIND!=='supervisor')throw Error('Wrong host')
 const binding={...await identity(pid),resumeAt:Date.now()+90000}
 if(binding.state==='T'||binding.state==='t')throw Error('Worker already suspended')
 const directory=await mkdtemp('/tmp/stage-four-resume-')
 const log=await open(join(directory,'guard.log'),'wx',0o600)
 const child=spawn(process.execPath,[fileURLToPath(import.meta.url),'guard',JSON.stringify(binding),directory],{detached:true,env:{},stdio:['ignore',log.fd,log.fd]})
 child.on('error',()=>{});child.unref();await log.close()
 let acknowledgement
 for(let i=0;i<40;i++){
  try{acknowledgement=JSON.parse(await readFile(join(directory,'armed.json'),'utf8'));break}catch{await pause(50)}
 }
 if(!guardReady(binding,acknowledgement,await identity(pid),Date.now()))throw Error('Resume guard not ready; no suspension')
 process.kill(pid,'SIGSTOP')
 const observed=await identity(pid)
 if(!same(binding,observed)||!['T','t'].includes(observed.state)){
  await resume(binding);throw Error('Suspension not established; resumed')
 }
 return {directory,pid:binding.pid,start:binding.start,stoppedAt:Date.now(),resumeAt:binding.resumeAt}
}
if(process.argv[1]===fileURLToPath(import.meta.url)){
 try{
  if(process.argv[2]==='guard')await guard(JSON.parse(process.argv[3]),process.argv[4])
  else if(process.argv[2]==='arm')console.log(JSON.stringify(await arm(Number(process.argv[3]))))
  else throw Error('Explicit mode required')
 }catch{console.error('Primary pause preparation failed; inspect fixed metadata and resume state.');process.exitCode=1}
}
