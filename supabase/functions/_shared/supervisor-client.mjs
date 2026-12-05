import {readBounded} from './http.mjs'

export function supervisorClient({url,secret,fetcher=fetch}) {
 const origin=new URL(url)
 const labels=origin.hostname.split('.')
 const publicHost=labels.length>=2&&/^[a-z]+$/.test(labels.at(-1))&&labels.every(label=>/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))&&!['ts.net','localhost','local','internal','lan','home.arpa'].some(suffix=>origin.hostname===suffix||origin.hostname.endsWith('.'+suffix))
 if(!publicHost||origin.protocol!=='https:'||!origin.hostname.includes('.')||origin.hostname.endsWith('.ts.net')||origin.hostname.endsWith('.local')||origin.port||origin.username||origin.password||origin.search||origin.hash||origin.pathname!=='/'||typeof secret!=='string'||secret.length<32)throw Error('Hosted supervision unavailable')
 return async(input,signal)=>{
  const r=await fetcher(new URL(input.capabilities===true?'/voice-capabilities':'/setup',origin),{method:input.capabilities===true?'GET':'POST',redirect:'error',signal,
   headers:{'Content-Type':'application/json','X-Journal-Service-Secret':secret},...(input.capabilities===true?{}:{body:JSON.stringify(input)})})
  const body=await readBounded(r.body,signal,65536)
  return new Response(body,{status:r.status,headers:{'Content-Type':'application/json'}})
 }
}
