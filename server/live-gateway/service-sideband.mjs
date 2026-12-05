import WebSocket from 'ws'
import {openAIHeaders} from '../../supabase/functions/_shared/openai-project.mjs'
import {createResponsesToolSession} from './live-responses.mjs'

// Lifecycle queue remains metadata-only. Explicit Responses sessions consume tool events separately.
// Never retain reflected audio, captions, model text or arbitrary provider errors.
export async function attachSideband(id,key,{dial=(url,options)=>new WebSocket(url,options),pingMs=15000,pongMs=10000,responses,signal}={}) {
 if(signal?.aborted)throw Error('Sideband unavailable')
 if(responses&&responses.binding?.providerID!==id)throw Error('Invalid Responses session binding')
 let socket
 const sends=new Set()
 const queue=[];let wake,ended=false,heartbeat,deadline
 const send=event=>new Promise((resolve,reject)=>{
  if(ended||socket.readyState!==WebSocket.OPEN)return reject(Error('Sideband unavailable'))
  const done=error=>{sends.delete(done);error?reject(Error('Sideband unavailable')):resolve()}
  sends.add(done)
  try{socket.send(JSON.stringify(event),done)}catch{done(true)}
 })
 const toolSession=responses?createResponsesToolSession({...responses,send,fail:()=>{socket.terminate();stop()}}):null
 const abort=()=>{socket.terminate();stop()}
 const stop=()=>{signal?.removeEventListener('abort',abort);clearInterval(heartbeat);clearTimeout(deadline);ended=true;for(const done of sends)done(true);toolSession?.stop();wake?.();wake=null}
 socket=dial('wss://api.openai.com/v1/live/sessions/'+encodeURIComponent(id)+'/attach',{
  headers:openAIHeaders(key),handshakeTimeout:5000,maxPayload:1024*1024,perMessageDeflate:false})
 signal?.addEventListener('abort',abort,{once:true})
 socket.on('message',bytes=>{
  try {
   const event=JSON.parse(bytes.toString())
   if(ended)return
   if(event.session?.id && event.session.id!==id)return
   if(['session.delegation.created','response.event','error','session.updated','session.instructions.appended','session.commentary.appended'].includes(event.type)){
    toolSession?.receive(event);return
   }
   if(!['session.usage.updated','session.closed'].includes(event.type))return
   if(event.type==='session.closed')toolSession?.stop()
   const seconds=event.usage?.seconds
   const value={type:event.type,sessionID:id,...(typeof seconds==='number'&&Number.isFinite(seconds)&&seconds>=0&&seconds<=1e12?{seconds}:{})}
   if(queue.length>=16){socket.terminate();stop();return}
   queue.push(value);wake?.();wake=null
  }catch{/* Content never enters errors or logs. */}
 })
 socket.on('close',stop);socket.on('error',stop)
 socket.on('pong',()=>{clearTimeout(deadline);deadline=null})
 await new Promise((resolve,reject)=>{socket.once('open',resolve);socket.once('error',()=>reject(Error('Sideband unavailable')));socket.once('close',()=>reject(Error('Sideband unavailable')));if(signal?.aborted)abort()})
 if(ended||signal?.aborted){socket.terminate();stop();throw Error('Sideband unavailable')}
 heartbeat=setInterval(()=>{
  if(deadline||ended)return
  deadline=setTimeout(()=>{socket.terminate();stop()},pongMs)
  try{socket.ping()}catch{socket.terminate();stop()}
 },pingMs)
 return {
  activateResponses:()=>toolSession?.activate(),
  stopResponses:()=>toolSession?.stop(),
  events:{async *[Symbol.asyncIterator](){while(true){if(queue.length){yield queue.shift();continue}if(ended)return;await new Promise(resolve=>wake=resolve)}}},
  closeSession:()=>send({type:'session.close'}),
  dispose(){socket.terminate();stop()},
 }
}
