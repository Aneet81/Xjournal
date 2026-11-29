import {requireOpenAIProject} from '../../supabase/functions/_shared/openai-project.mjs';
import {ControlStore} from './control-store.mjs';
import {createLiveGateway} from './gateway.mjs';
import {ownerAuthenticator} from './auth.mjs';
import path from 'node:path';
export function startupConfiguration(env) {
 requireOpenAIProject(env.OPENAI_PROJECT_ID);
 if(env.LIVE_GATEWAY_ENABLED!=='1'||env.GATEWAY_RENEWABLE_AUTH_ENABLED!=='1')throw Error('Gateway disabled');
 const host=env.BIND_HOST??'127.0.0.1',port=Number(env.PORT??8787);
 if(!['127.0.0.1','::1','localhost'].includes(host)||!Number.isInteger(port)||port<1||port>65535)throw Error('Invalid local bind');
 if(!env.OPENAI_API_KEY||!env.SUPABASE_URL||!env.SUPABASE_PUBLISHABLE_KEY||!path.isAbsolute(env.GATEWAY_CONTROL_PATH??''))throw Error('Missing server configuration');
 let policy;try{policy=JSON.parse(env.GATEWAY_CONTROL_POLICY??'');}catch{throw Error('Explicit policy required');}
 // Leave time for an SDK refresh and the app's existing 15-second End drain.
 if(!Number.isSafeInteger(policy?.leaseMs)||policy.leaseMs<60000)throw Error('Lease too short');
 return {host,port,policy,file:env.GATEWAY_CONTROL_PATH};
}
export async function startConfiguredGateway(env,{makeStore=(file,p)=>new ControlStore(file,p),makeGateway=createLiveGateway,makeAuthenticator=ownerAuthenticator}={}) {
 let store,gateway;
 try{
  const config=startupConfiguration(env);
  const authenticate=makeAuthenticator({supabaseURL:env.SUPABASE_URL,publishableKey:env.SUPABASE_PUBLISHABLE_KEY});
  store=makeStore(config.file,config.policy);await store.call('flush'); // Validate protected DB/policy before listening.
  const respond=({operation,bytes,authorization,requestID,signal})=>fetch(new URL('/functions/v1/journal-ai/'+operation,env.SUPABASE_URL),{
   method:'POST',redirect:'error',signal,headers:{Authorization:authorization,apikey:env.SUPABASE_PUBLISHABLE_KEY,'Content-Type':'application/json',...(requestID?{'X-Client-Request-Id':requestID}:{})},body:bytes});
  gateway=makeGateway({authenticate,openAIKey:env.OPENAI_API_KEY,controlStore:store,respond});
  await new Promise((resolve,reject)=>{
   const failed=()=>reject(Error('Local bind unavailable'));gateway.server.once('error',failed);
   gateway.server.listen(config.port,config.host,()=>{gateway.server.off('error',failed);resolve();});
  });
  let stopping;
  const shutdown=()=>stopping??=(async()=>{try{await gateway.shutdown();}finally{await store.close();}})();
  return {gateway,shutdown};
 }catch{
  if(gateway)try{await gateway.shutdown();}catch{}
  if(store)try{await store.close();}catch{}
  throw Error('Gateway startup refused'); // Never echo environment, keys, path or SDK errors.
 }
}
