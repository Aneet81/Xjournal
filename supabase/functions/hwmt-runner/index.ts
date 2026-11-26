import { OPENAI_PROJECT_ID, openAIHeaders } from "../_shared/openai-project.mjs";
// Service-to-service only. Never accepts an account ID, prompt or arbitrary URL from a caller.
// @ts-ignore pure module is also exercised by the offline Node harness.
import { runTick } from './core.mjs';
Deno.serve(async request => {
  const expected=Deno.env.get('HWMT_RUNNER_SECRET');
  const actual=request.headers.get('x-hwmt-runner-secret');
  if(request.method!=='POST'||!expected||actual!==expected)return new Response('Unauthorized',{status:401});
  const key=Deno.env.get('OPENAI_API_KEY');
  const secretKeys=JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS')??'{}');
  const admin=secretKeys.default??Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const endpoint=Deno.env.get('SUPABASE_URL');
  if(!key||!admin||!endpoint||Deno.env.get('OPENAI_PROJECT_ID')!==OPENAI_PROJECT_ID)return Response.json({state:'configuration_required'},{status:503});
  async function rpc(name,params){
    const headers={'apikey':admin,'Content-Type':'application/json',...(!admin.startsWith('sb_secret_')?{Authorization:`Bearer ${admin}`}:{})};
    const r=await fetch(`${endpoint}/rest/v1/rpc/${name}`,{method:'POST',headers,body:JSON.stringify(params),signal:AbortSignal.timeout(15000)});
    if(!r.ok)throw new Error('database_request_failed');return await r.json();
  }
  async function respond(body,id){
    const r=await fetch('https://api.openai.com/v1/responses',{method:'POST',headers:{...openAIHeaders(key),'Content-Type':'application/json','X-Client-Request-Id':id},body:JSON.stringify(body),signal:AbortSignal.timeout(45000)});
    if(!r.ok)throw new Error('provider_http');const envelope=await r.json();
    if(envelope.status!=='completed')throw new Error('provider_incomplete');
    const content=(envelope.output??[]).flatMap(x=>x.content??[]);
    if(content.some(x=>x.type==='refusal'))throw new Error('provider_refusal');
    const text=content.find(x=>x.type==='output_text')?.text;
    if(typeof text!=='string')throw new Error('provider_output');return JSON.parse(text);
  }
  try{const result=await runTick({rpc,respond,now:undefined});return Response.json(result,{status:result.state==='worker_unavailable'?503:200});}catch{return Response.json({state:'worker_unavailable'},{status:503});}
});
