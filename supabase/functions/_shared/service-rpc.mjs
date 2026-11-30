import {readBounded} from './http.mjs'

// Fixed server configuration, never a client-supplied URL or credential.
export function createServiceRPC({base,key,fetcher=fetch,timeoutMs=10000}) {
 if(typeof key!=='string'||!key)throw Error('Service coordination unavailable')
 const origin=new URL(base)
 const hosted=origin.protocol==='https:'&&origin.hostname.endsWith('.supabase.co')
 const local=origin.protocol==='http:'&&['127.0.0.1','localhost','[::1]','kong'].includes(origin.hostname)
 if((!hosted&&!local)||origin.username||origin.password||origin.search||origin.hash||origin.pathname!=='/')throw Error('Invalid service origin')
 return async(name,params,signal)=>{
  if(!/^[a-z_]+$/.test(name))throw Error('Invalid service operation')
  const bounded=signal?AbortSignal.any([signal,AbortSignal.timeout(timeoutMs)]):AbortSignal.timeout(timeoutMs)
  const r=await fetcher(new URL('/rest/v1/rpc/'+name,origin),{method:'POST',redirect:'error',signal:bounded,
   headers:{apikey:key,...(!key.startsWith('sb_secret_')?{Authorization:'Bearer '+key}:{}),'Content-Type':'application/json'},body:JSON.stringify(params)})
  if(!r.ok)throw Error('Service coordination unavailable')
  // PostgREST returns 204 for PostgreSQL functions declared RETURNS void.
  if(r.status===204)return null
  return JSON.parse(await readBounded(r.body,bounded,5*1024*1024))
 }
}
