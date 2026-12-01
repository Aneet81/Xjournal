import {json,readBounded} from '../_shared/http.mjs'
import {checkTalkAccess,validBearer,uuidPattern} from '../_shared/talk-access.mjs'
import {validResponseRequest,validRequestID} from '../_shared/ai-request.mjs'

// Short Auth/consent admission and status only. No provider call or background task here.
export function createHandler({supabaseURL,publishableKey,rpc,providerEnabled=false,fetcher=fetch}) {
 const base=new URL(supabaseURL)
 return async request=>{
  const route=new URL(request.url)
  if(route.search||!['/journal-work','/functions/v1/journal-work'].includes(route.pathname))return json(400,{error:'Invalid route'})
  if(request.method!=='POST')return json(405,{error:'Use POST'})
  const authorization=request.headers.get('Authorization')
  if(!validBearer(authorization))return json(401,{error:'Sign in required'})
  const signal=AbortSignal.any([request.signal,AbortSignal.timeout(20_000)])
  try {
   const access=await checkTalkAccess(base,{Authorization:authorization,apikey:publishableKey},signal,fetcher)
   if(!access.grant)return json(access.status,{error:'Journal access unavailable'})
   const g=access.grant,identity={p_owner:g.owner,p_session:g.sessionID,p_consent:g.consentID}
   if(request.headers.get('Content-Type')!=='application/json'||request.headers.has('Origin')||request.headers.has('Content-Encoding'))return json(400,{error:'Invalid request'})
   const input=JSON.parse(await readBounded(request.body,signal,3*1024*1024))
   if(input.action==='capabilities'&&Object.keys(input).length===1){const readiness=await rpc('journal_service_readiness',{},signal);return json(200,{...readiness,allowNew:providerEnabled&&readiness.allowNew===true})}
   if(input.action==='pulse' && uuidPattern.test(input.talkID??'') && typeof input.close==='boolean' && Object.keys(input).length===3) {
    return json(200,await rpc('pulse_journal_call',{...identity,p_talk:input.talkID,p_close:input.close},signal))
   }
   if(!validRequestID(input.id))return json(400,{error:'Invalid request identity'})
   if(input.action==='poll'&&Object.keys(input).length===2)return json(200,await rpc('read_journal_work',{...identity,p_id:input.id.toLowerCase()},signal))
   if(input.action!=='submit'||Object.keys(input).length!==4)return json(400,{error:'Invalid request'})
   if(!providerEnabled)return json(503,{error:'New AI work paused'})
   const talk=input.operation==='talkOrganization'
   if(talk ? !input.body||Object.keys(input.body).length!==2||!uuidPattern.test(input.body.sessionID??'')||!Number.isSafeInteger(input.body.revision)||input.body.revision<1 : !validResponseRequest(input.body,input.operation))return json(400,{error:'Invalid work'})
   const accepted=await rpc('enqueue_journal_work',{...identity,p_id:input.id.toLowerCase(),p_operation:input.operation,p_body:input.body},signal)
   signal.throwIfAborted()
   return json(202,accepted)
  }catch(error){return json(error instanceof RangeError?413:503,{error:'Saved work is kept; reconnect to check its status'})}
 }
}
