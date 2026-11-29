import {createServiceRPC} from "../../supabase/functions/_shared/service-rpc.mjs"
import http from 'node:http'
import {timingSafeEqual} from 'node:crypto'
import {Readable} from 'node:stream'
import {readBounded,json} from '../../supabase/functions/_shared/http.mjs'
import {requireOpenAIProject} from '../../supabase/functions/_shared/openai-project.mjs'
import {createCallSupervisor} from './call-supervisor.mjs'
import {attachSideband} from './service-sideband.mjs'
import {runWork} from './work-runner.mjs'

export const serviceRPC=createServiceRPC
export async function startJournalService(env,{fetcher=fetch,attach=attachSideband,now=Date.now}={}) {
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
 const supervisor=createCallSupervisor({rpc,key:env.OPENAI_API_KEY,attach,fetcher,kind,hostGroup})
 let draining=false,ticking=false,working=0,lastHeartbeat=0
 const expected=Buffer.from(env.JOURNAL_SERVICE_SECRET)
 const server=http.createServer(async(req,res)=>{
  const supplied=Buffer.from(req.headers['x-journal-service-secret']??'')
  let response
  if(req.method==='GET'&&req.url==='/healthz')response=json(!draining&&now()-lastHeartbeat<15000?200:503,{healthy:!draining&&now()-lastHeartbeat<15000})
  else if(supplied.length!==expected.length||!timingSafeEqual(supplied,expected))response=json(401,{error:'Unavailable'})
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
 const timer=setInterval(()=>{
  if(!ticking){ticking=true;void supervisor.tick().then(()=>lastHeartbeat=now()).catch(()=>{}).finally(()=>ticking=false)}
  if(!draining&&kind==='supervisor'&&env.XJOURNAL_TALK_OPENAI_ENABLED==='1'&&working<4){working++;void runWork({rpc,key:env.OPENAI_API_KEY,fetcher}).catch(()=>{}).finally(()=>working--)}
 },5000)
 return {server,supervisor,async shutdown(){draining=true;clearInterval(timer);await supervisor.shutdown();server.close();}}
}
