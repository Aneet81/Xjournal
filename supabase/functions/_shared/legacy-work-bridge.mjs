import {json} from './http.mjs'

// Older wire formats use the SAME durable store/worker. This never calls OpenAI.
export async function legacyWork({grant,operation,body,rpc,signal,maxWaitMs=100000,pause=()=>new Promise(r=>setTimeout(r,1000))}) {
 const canonical=value=>JSON.stringify(value,(_,v)=>v&&typeof v==='object'&&!Array.isArray(v)?Object.fromEntries(Object.keys(v).sort().map(k=>[k,v[k]])):v)
 const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(operation+':'+canonical(body)))
 const id=Array.from(new Uint8Array(hash),v=>v.toString(16).padStart(2,'0')).join('')
 const identity={p_owner:grant.owner,p_session:grant.sessionID,p_consent:grant.consentID}
 const accepted=await rpc('enqueue_journal_work',{...identity,p_id:id,p_operation:operation,p_body:body},signal)
 const until=Date.now()+maxWaitMs
 do {
  signal.throwIfAborted()
  const current=await rpc('read_journal_work',{...identity,p_id:accepted.id},signal)
  if(current.state==='complete'&&current.result)return json(200,current.result)
  if(['unknown','denied','rejected'].includes(current.state))return json(503,{error:'Saved request held; no duplicate was dispatched'})
  if(Date.now()>=until)break
  await pause()
 }while(true)
 return json(503,{error:'Saved request is still processing; retry checks the same work'})
}
