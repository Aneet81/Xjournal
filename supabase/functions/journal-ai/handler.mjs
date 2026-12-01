import {json,readBounded} from '../_shared/http.mjs'
import {checkTalkAccess,validBearer} from '../_shared/talk-access.mjs'
import {validResponseRequest,validRequestID} from '../_shared/ai-request.mjs'
import {legacyWork} from '../_shared/legacy-work-bridge.mjs'

// Compatibility wire adapter only. Every account and client version uses the same durable worker.
export function createHandler({supabaseURL,publishableKey,providerEnabled=false,rpc,fetcher=fetch,maxWaitMs=100000}) {
 const base=new URL(supabaseURL)
 return async request=>{
  if(request.method!=='POST')return json(405,{error:'Use POST'})
  const authorization=request.headers.get('Authorization')
  if(!validBearer(authorization))return json(401,{error:'Sign in required'})
  const signal=AbortSignal.any([request.signal,AbortSignal.timeout(120000)])
  try {
   const access=await checkTalkAccess(base,{Authorization:authorization,apikey:publishableKey},signal,fetcher)
   if(!access.grant)return json(access.status,{error:'Journal access unavailable'})
   if(request.headers.has('Origin')||request.headers.get('Content-Type')!=='application/json'||request.headers.has('Content-Encoding'))return json(400,{error:'Invalid request'})
   const url=new URL(request.url),route=url.pathname.match(/^(?:\/functions\/v1)?\/journal-ai(?:\/(organization|reflection|dayMemoryEvidence|legacyOrganization))?$/)
   const selected=request.headers.get('X-Journal-Operation'),requestID=request.headers.get('X-Client-Request-Id')
   if(!route||url.search||(selected&&route[1]&&selected!==route[1])||(requestID!==null&&!validRequestID(requestID)))return json(400,{error:'Invalid route or identity'})
   const operation=selected??route[1],body=JSON.parse(await readBounded(request.body,signal,2*1024*1024))
   if(!validResponseRequest(body,operation))return json(400,{error:'Invalid work'})
   if(!providerEnabled||typeof rpc!=='function')return json(503,{error:'New work paused'})
   return await legacyWork({grant:access.grant,operation,body,rpc,signal,maxWaitMs})
  }catch(error){return json(error instanceof RangeError?413:503,{error:'Saved request retained; reconnect to check its result'})}
 }
}
