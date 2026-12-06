import {createServiceRPC} from "../../supabase/functions/_shared/service-rpc.mjs"
import http from 'node:http'
import {timingSafeEqual} from 'node:crypto'
import {Readable} from 'node:stream'
import {readBounded,json} from '../../supabase/functions/_shared/http.mjs'
import {requireOpenAIProject} from '../../supabase/functions/_shared/openai-project.mjs'
import {createCallSupervisor} from './call-supervisor.mjs'
import {attachSideband} from './service-sideband.mjs'
import {runWork} from './work-runner.mjs'
import {responsesActivation,voiceObserver} from './responses-activation.mjs'

export const serviceRPC=createServiceRPC
export async function startJournalService(env,{fetcher=fetch,attach=attachSideband,now=Date.now,scheduler={setInterval,clearInterval},responsesBackend}={}) {
 requireOpenAIProject(env.OPENAI_PROJECT_ID)
 const kind=env.JOURNAL_SERVICE_KIND,hostGroup=env.JOURNAL_SERVICE_HOST_GROUP
 if(kind==='supervisor'&&env.XJOURNAL_TALK_OPENAI_ENABLED!=='1')throw Error('Primary service disabled')
 if(env.JOURNAL_SERVICE_ENABLED!=='1'||!['supervisor','watchdog'].includes(kind)||!hostGroup||hostGroup.length>128||!env.OPENAI_API_KEY||!env.SUPABASE_SERVICE_ROLE_KEY||typeof env.JOURNAL_SERVICE_SECRET!=='string'||env.JOURNAL_SERVICE_SECRET.length<32)throw Error('Service configuration unavailable')
 if(env.RAILWAY_PROJECT_ID&&(!env.RAILWAY_REPLICA_REGION||hostGroup!=='railway:'+env.RAILWAY_REPLICA_REGION))throw Error('Railway failure-domain configuration mismatch')
 const base=new URL(env.SUPABASE_URL)
 if(base.protocol!=='https:'||!base.hostname.endsWith('.supabase.co')||base.username||base.password||base.port||base.search||base.hash||base.pathname!=='/')throw Error('Service configuration unavailable')
 const host=env.BIND_HOST,port=Number(env.PORT)
 if(!['127.0.0.1','::1','0.0.0.0','::'].includes(host)||!Number.isInteger(port)||port<1||port>65535)throw Error('Explicit service bind required')
 const rpc=serviceRPC({base,key:env.SUPABASE_SERVICE_ROLE_KEY,fetcher})
 const selectResponses=responsesActivation({rpc,enabled:env.JOURNAL_RESPONSES_ENABLED==='1',now,observe:voiceObserver(line=>process.stdout.write(line))})
 const supervisor=createCallSupervisor({rpc,key:env.OPENAI_API_KEY,attach,fetcher,kind,hostGroup,responsesBackend,selectResponses})
 let draining=false,ticking=null,lastHeartbeat=0,stopping
 const working=new Set()
 const expected=Buffer.from(env.JOURNAL_SERVICE_SECRET)
 const server=http.createServer(async(req,res)=>{
  const supplied=Buffer.from(req.headers['x-journal-service-secret']??'')
  let response
  if(req.method==='GET'&&req.url==='/healthz')response=json(!draining&&now()-lastHeartbeat<15000?200:503,{healthy:!draining&&now()-lastHeartbeat<15000})
  else if(supplied.length!==expected.length||!timingSafeEqual(supplied,expected))response=json(401,{error:'Unavailable'})
  else if(req.method==='GET'&&req.url==='/voice-capabilities')response=json(!draining&&now()-lastHeartbeat<15000?200:503,{protocol:1,responses:env.JOURNAL_RESPONSES_ENABLED==='1'})
  else if(req.method==='GET'&&req.url==='/ready')response=json(!draining&&now()-lastHeartbeat<15000?200:503,{ready:!draining&&now()-lastHeartbeat<15000})
  else if(draining||kind!=='supervisor'||req.method!=='POST'||req.url!=='/setup'||req.headers['content-type']!=='application/json')response=json(503,{error:'Call admission unavailable'})
  else {
   let input
   try {
    input=JSON.parse(await readBounded(Readable.toWeb(req),AbortSignal.timeout(5000),65536))
    const answer=await supervisor.setup(input)
    if(res.destroyed){await supervisor.closeTalk(input.grant.owner,input.talkID);return}
    response=json(201,answer)
   }catch{response=json(503,{error:'Call state retained; setup unavailable'})}
  }
  if(!res.destroyed){res.writeHead(response.status,Object.fromEntries(response.headers));res.end(await response.text())}
 })
 server.headersTimeout=5000;server.requestTimeout=30000;server.maxHeadersCount=32
 await supervisor.tick();lastHeartbeat=now()
 await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(port,host,resolve)})
 const timer=scheduler.setInterval(()=>{
  if(draining)return
  if(!ticking)ticking=supervisor.tick().then(()=>lastHeartbeat=now()).catch(()=>{}).finally(()=>ticking=null)
  if(kind==='supervisor'&&env.XJOURNAL_TALK_OPENAI_ENABLED==='1'&&working.size<4){
   // Register before the asynchronous claim returns, including work not dispatched yet.
   const work=runWork({rpc,key:env.OPENAI_API_KEY,fetcher}).catch(()=>{}).finally(()=>working.delete(work))
   working.add(work)
  }
 },5000)
 return {server,supervisor,shutdown(){
  if(stopping)return stopping
  draining=true;scheduler.clearInterval(timer)
  stopping=(async()=>{
   // A watchdog tick may still be attaching an orphan; settle it before closing calls.
   await ticking
   await supervisor.shutdown()
   // Keep the listener alive (rejecting admission) and work renewals running until saved/held.
   await Promise.allSettled([...working])
   await new Promise((resolve,reject)=>server.close(error=>error?reject(error):resolve()))
  })()
  return stopping
 }}
}
