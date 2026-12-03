import WebSocket from 'ws'
import {openAIHeaders} from '../../supabase/functions/_shared/openai-project.mjs'
import {createResponsesToolSession} from './live-responses.mjs'

// Lifecycle queue remains metadata-only. Explicit Responses sessions consume tool events separately.
// Never retain reflected audio, captions, model text or arbitrary provider errors.
export async function attachSideband(id,key,{dial=(url,options)=>new WebSocket(url,options),pingMs=15000,pongMs=10000,responses}={}) {
 if(responses&&responses.binding?.providerID!==id)throw Error('Invalid Responses session binding')
 let socket
 const queue=[];let wake,ended=false,heartbeat,deadline
 const send=event=>new Promise((resolve,reject)=>{
  if(ended||socket.readyState!==WebSocket.OPEN)return reject(Error('Sideband unavailable'))
  socket.send(JSON.stringify(event),error=>error?reject(Error('Sideband unavailable')):resolve())
 })
 const toolSession=responses?createResponsesToolSession({...responses,send,fail:()=>{socket.terminate();stop()}}):null
 const stop=()=>{clearInterval(heartbeat);clearTimeout(deadline);ended=true;toolSession?.stop();wake?.();wake=null}
 socket=dial('wss://api.openai.com/v1/live/sessions/'+encodeURIComponent(id)+'/attach',{
  headers:openAIHeaders(key),handshakeTimeout:5000,maxPayload:1024*1024,perMessageDeflate:false})
 socket.on('message',bytes=>{
  try {
   const event=JSON.parse(bytes.toString())
   if(ended)return
   if(event.session?.id && event.session.id!==id)return
   if(['session.delegation.created','response.event','error'].includes(event.type)){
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
 await new Promise((resolve,reject)=>{socket.once('open',resolve);socket.once('error',()=>reject(Error('Sideband unavailable')));socket.once('close',()=>reject(Error('Sideband unavailable')))})
 heartbeat=setInterval(()=>{
  if(deadline||ended)return
  deadline=setTimeout(()=>{socket.terminate();stop()},pongMs)
  try{socket.ping()}catch{socket.terminate();stop()}
 },pingMs)
 return {
  activateResponses:()=>toolSession?.activate(),
  stopResponses:()=>toolSession?.stop(),
  events:{async *[Symbol.asyncIterator](){while(true){if(queue.length){yield queue.shift();continue}if(ended)return;await new Promise(resolve=>wake=resolve)}}},
  closeSession:()=>new Promise((resolve,reject)=>{
   if(socket.readyState!==WebSocket.OPEN)return reject(Error('Sideband unavailable'))
   socket.send(JSON.stringify({type:'session.close'}),error=>error?reject(Error('Sideband unavailable')):resolve())
  }),
  dispose(){socket.terminate();stop()},
 }
}
