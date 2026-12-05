// Temporary stage-four launch target only. The ordinary Docker/start command is unchanged.
// Keep PID1 alive while the independently guarded fault test suspends the service child.
import {spawn} from 'node:child_process'
import {constants} from 'node:os'
import {fileURLToPath} from 'node:url'

if(process.env.JOURNAL_SERVICE_KIND!=='supervisor'||!process.env.JOURNAL_RESPONSES_PILOT){
 process.stderr.write('Pilot parent requires an isolated supervisor selection\n')
 process.exitCode=1
}else{
 const child=spawn(process.execPath,[fileURLToPath(new URL('./journal-service-start.mjs',import.meta.url))],{
  cwd:fileURLToPath(new URL('.',import.meta.url)),env:process.env,stdio:'inherit'
 })
 let stopping=false
 const forward=signal=>{if(!stopping){stopping=true;child.kill(signal)}}
 const terminate=()=>forward('SIGTERM'),interrupt=()=>forward('SIGINT')
 process.on('SIGTERM',terminate);process.on('SIGINT',interrupt)
 child.once('error',()=>{process.stderr.write('Pilot worker launch or control failed\n');process.exitCode=1})
 child.once('close',(code,signal)=>{
  process.removeListener('SIGTERM',terminate);process.removeListener('SIGINT',interrupt)
  process.exitCode=Number.isInteger(code)&&code>=0&&code<=255?code:constants.signals[signal]?128+constants.signals[signal]:1
 })
}
