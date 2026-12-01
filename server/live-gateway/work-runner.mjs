import {openAIHeaders} from '../../supabase/functions/_shared/openai-project.mjs'
import {validResponseRequest} from '../../supabase/functions/_shared/ai-request.mjs'
import {readBounded} from '../../supabase/functions/_shared/http.mjs'
import {format,completedResult} from '../../supabase/functions/organize-talk/handler.mjs'
import {instructions} from '../../supabase/functions/organize-talk/instructions.mjs'

// Run outside short HTTP lifetimes. Only pre-dispatch leases may be reclaimed by SQL.
export async function runWork({rpc,key,fetcher=fetch,timeoutMs=600_000,renewMs=15_000,persistAttempts=5,persistPause=()=>new Promise(r=>setTimeout(r,250))}) {
 const w=await rpc('claim_journal_work',{})
 if(!w)return {state:'idle'}
 const identity={p_owner:w.user_id,p_id:w.id,p_claim:w.claim}
 const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),timeoutMs)
 let renewal,busy=false,dispatched=false
 const finish=(state,result=null)=>rpc('finish_journal_work',{...identity,p_state:state,p_result:result})
 try {
  if(w.operation!=='talkOrganization'&&!validResponseRequest(w.body,w.operation)){await finish('rejected');return {state:'rejected'}}
  const payload=await rpc('dispatch_journal_work',identity)
  if(!payload)return {state:'held'}
  if(payload.cached)return {state:'complete'}
  // SQL committed the dispatch marker before any bytes can leave for OpenAI.
  dispatched=true
  if(await rpc('journal_work_current',identity)!==true)return {state:'held'}
  const body=w.operation==='talkOrganization'?{model:'gpt-6-luna',store:false,instructions,max_output_tokens:65536,input:payload.transcript,text:{format}}:payload.body
  renewal=setInterval(()=>{
   if(busy)return;busy=true
   void rpc('journal_work_current',identity).then(ok=>{if(ok!==true)controller.abort()}).catch(()=>controller.abort()).finally(()=>{busy=false})
  },renewMs)
  const r=await fetcher('https://api.openai.com/v1/responses',{method:'POST',redirect:'error',signal:controller.signal,
   headers:{...openAIHeaders(key),'Content-Type':'application/json','X-Client-Request-Id':w.id},body:JSON.stringify(body)})
  if(!r.ok){
   await r.body?.cancel().catch(()=>{})
   // Server/timeout failures do not establish that inference never ran. Keep
   // their paid outcome held rather than making an identical submit retry it.
   const state=r.status>=500||r.status===408?'unknown':'rejected'
   await finish(state);return {state}
  }
  // Read failure is uncertain; a fully received invalid response is a known rejection.
  const bytes=await readBounded(r.body,controller.signal,4*1024*1024)
  let answer
  try {
   answer=JSON.parse(bytes)
   if(w.operation==='talkOrganization')answer=completedResult(answer)
   if(!answer||answer.status!=='completed')throw Error('Invalid complete response')
  }catch{await finish('rejected');return {state:'rejected'}}
  let saved
  for(let attempt=0;attempt<persistAttempts;attempt++) {
   try {
    // Finish atomically checks the exact source/grant; a completed save has released its coordination lease.
    saved=await finish('complete',answer);break
   }
   catch(error){if(attempt===persistAttempts-1)throw error;await persistPause()}
  }
  if(!saved)await finish('unknown').catch(()=>{})
  return {state:saved?'complete':'held'}
 }catch{
  if(dispatched)await finish('unknown').catch(()=>{})
  return {state:dispatched?'unknown':'held'}
 }finally{clearTimeout(timer);clearInterval(renewal)}
}
