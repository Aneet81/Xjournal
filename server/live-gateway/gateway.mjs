import {openAIHeaders} from '../../supabase/functions/_shared/openai-project.mjs';
import { sameTalkAccess } from '../../supabase/functions/_shared/talk-access.mjs';
import http from 'node:http';
import {identify} from './identity.mjs';
import {randomUUID} from 'node:crypto';
import {renewableAccess} from './renewal.mjs';
import {responseHandler} from './responses.mjs';
import WebSocket,{WebSocketServer} from 'ws';

const events=new Set(['session.start','session.input_audio.append','session.instructions.append','session.thinking.append','session.commentary.append','session.close']);
export function validEvent(bytes,started) {
  let event;try {event=JSON.parse(bytes.toString('utf8'));}catch{return false;}
  if(!event || !events.has(event.type) || (started ? event.type==='session.start' : event.type!=='session.start')) return false;
  if(event.type==='session.start') {
    const s=event.session;
    return !!s && s.model==='gpt-live-1' && s.store===false && s.delegation?.type==='client'
      && s.audio?.format?.type==='audio/pcm' && s.audio?.format?.rate===24000 && s.audio?.output?.voice==='meridian'
      && s.safety_identifier===undefined;
  }
  return true;
}
// Local candidate, not a public release gateway. No database writes,
// recording, arbitrary destination, model substitution or automatic reconnect/replay.
export function createLiveGateway({authenticate,openAIKey,connectUpstream,testLegacyVoice=false,
  respond,controlStore,responseClock, maxConnections=16,maxPending=16,maxPayload=1024*1024,maxBuffer=4*1024*1024,handshakeMs=5000,startMs=10000,heartbeatMs=30000,heartbeatTimeoutMs=10000,closeMs=2000,shutdownMs=30000}={}) {
  if(typeof authenticate!=='function' || !openAIKey || ![maxConnections,maxPending,maxPayload,maxBuffer,handshakeMs,startMs,heartbeatMs,heartbeatTimeoutMs,closeMs,shutdownMs].every(x=>Number.isSafeInteger(x)&&x>0)) throw Error('Invalid gateway configuration');
  const dial=connectUpstream ?? (()=>new WebSocket('wss://api.openai.com/v1/live/sessions',{
    headers:{...openAIHeaders(openAIKey)},maxPayload,perMessageDeflate:false,handshakeTimeout:handshakeMs}));
  const wss=new WebSocketServer({noServer:true,maxPayload,perMessageDeflate:false});
  const owners=new Set(),pairs=new Set(),pending=new Map();let stopping=false,shutdownPromise;const drainWaiters=new Set();
  const handleResponse=responseHandler({authenticate,respond,controlStore,clock:responseClock});
  const server=http.createServer(handleResponse);
  server.headersTimeout=10000;server.requestTimeout=300000;server.keepAliveTimeout=5000;server.maxHeadersCount=32;
  const reject=(socket,status)=>{if(!socket.destroyed&&!socket.writableEnded){socket.end(`HTTP/1.1 ${status} Rejected\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);}};
  server.on('upgrade',async(req,socket,head)=>{
    socket.on('error',()=>{});
    if(!testLegacyVoice)return reject(socket,410);
    if(stopping || req.url!=='/v1/live/sessions' || req.headers.origin || req.rawHeaders.filter((x,i)=>i%2===0&&x.toLowerCase()==='authorization').length!==1) return reject(socket,401);
    if(pending.size>=maxPending || owners.size>=maxConnections) return reject(socket,503);
    const controller=new AbortController();pending.set(controller,socket);
    let owner,initialIdentity,upstream,accessLease,reserved=false,upgraded=false,handshakeFinished=false;
    const timer=setTimeout(()=>{controller.abort();if(!upgraded){upstream?.terminate();reject(socket,504);}},handshakeMs);timer.unref();
    const disconnected=()=>controller.abort();socket.once('close',disconnected);
    try {
      const bounded=async promise=>{
        let abort;
        const deadline=new Promise((_,reject)=>{abort=()=>reject(Error('Handshake cancelled'));controller.signal.addEventListener('abort',abort,{once:true});if(controller.signal.aborted)abort();});
        try{return await Promise.race([promise,deadline]);}finally{controller.signal.removeEventListener('abort',abort);}
      };
      initialIdentity=await bounded(identify(authenticate,req.headers.authorization,controller.signal));
      owner=initialIdentity?.owner;
      if(controller.signal.aborted || socket.destroyed || stopping) return;
      if(!owner) return reject(socket,401);
      if(owners.has(owner) || owners.size>=maxConnections) return reject(socket,429);
      owners.add(owner);reserved=true;
      if(controlStore){
        const acquiring=controlStore.acquire(owner,'live',randomUUID()).then(result=>{accessLease=result;if(handshakeFinished&&!upgraded&&result)void controlStore.release(result.id,owner).catch(()=>{});return result;});
        accessLease=await bounded(acquiring);
        if(!accessLease)return reject(socket,429);
        if(controller.signal.aborted||socket.destroyed||stopping)return;
      }
      if(initialIdentity.expiresAt<=Date.now()||(accessLease&&accessLease.expires<=Date.now()))return reject(socket,401);
      if(initialIdentity.sessionID!==null){
        const checked=await bounded(identify(authenticate,req.headers.authorization,controller.signal));
        if(controller.signal.aborted||socket.destroyed||stopping)return;
        if(!sameTalkAccess(checked,initialIdentity))return reject(socket,401);
        initialIdentity={...checked,expiresAt:Math.min(initialIdentity.expiresAt,checked.expiresAt)};
      }
      if(initialIdentity.expiresAt<=Date.now())return reject(socket,401);
      // The caller's JWT/headers/path never flow to the provider connection.
      upstream=dial(openAIKey);
      await bounded(new Promise((resolve,reject)=>{upstream.once('open',resolve);upstream.once('error',()=>reject(Error('Upstream unavailable')));upstream.once('close',()=>reject(Error('Upstream closed')));}));
      if(controller.signal.aborted || socket.destroyed || stopping){upstream.terminate();return;}
      wss.handleUpgrade(req,socket,head,client=>{
        upgraded=true;const pair={client,upstream};pairs.add(pair);let started=false,closed=false,cleaned=false,closeTimer,access;
        const timers=new Set();
        const clearTimers=()=>{for(const t of timers){clearTimeout(t);clearInterval(t);}timers.clear();};
        const cleanup=()=>{
          if(cleaned||client.readyState!==WebSocket.CLOSED||upstream.readyState!==WebSocket.CLOSED)return;
          cleaned=true;
          access?.stop();clearTimers();clearTimeout(closeTimer);owners.delete(owner);pairs.delete(pair);
          if(accessLease)void controlStore.release(accessLease.id,owner).catch(()=>{});
          if(!pairs.size)for(const resolve of drainWaiters)resolve();
        };
        const close=(code=1011)=>{
          if(closed)return;closed=true;access?.stop();clearTimers();
          closeTimer=setTimeout(()=>{client.terminate();upstream.terminate();},closeMs);closeTimer.unref();
          for(const ws of [client,upstream])if(ws.readyState===WebSocket.OPEN)ws.close(code);else if(ws.readyState!==WebSocket.CLOSED)ws.terminate();
          cleanup();
        };
        const startTimer=setTimeout(()=>close(1008),startMs);startTimer.unref();timers.add(startTimer);
        // Control ping/pong never modifies, replays or invents application/audio events.
        for(const ws of [client,upstream]){
          let awaiting=false,pongTimer;
          ws.on('pong',()=>{awaiting=false;clearTimeout(pongTimer);timers.delete(pongTimer);});
          const heartbeat=setInterval(()=>{
            if(closed||ws.readyState!==WebSocket.OPEN||awaiting)return;
            awaiting=true;
            pongTimer=setTimeout(()=>close(1011),heartbeatTimeoutMs);pongTimer.unref();timers.add(pongTimer);
            ws.ping(error=>{if(error)close();});
          },heartbeatMs);heartbeat.unref();timers.add(heartbeat);
        }
        const forward=(target,data,isBinary)=>{
          if(access&&!access.valid()){close(1008);client.terminate();upstream.terminate();return;}
          if(target.readyState!==WebSocket.OPEN || target.bufferedAmount+data.length>maxBuffer){close(1013);return;}
          target.send(data,{binary:isBinary},error=>{if(error)close();});
        };
        if(accessLease)access=renewableAccess({owner,initialIdentity,authorization:req.headers.authorization,lease:accessLease,store:controlStore,authenticate,
          send:event=>forward(client,Buffer.from(JSON.stringify(event)),false),
          deny:()=>{close(1008);client.terminate();upstream.terminate();}});
        client.on('message',(data,binary)=>{
          if(!binary&&access?.consume(data.toString('utf8')))return;
          if(binary || !validEvent(data,started)){close(1008);return;}
          started=true;clearTimeout(startTimer);timers.delete(startTimer);forward(upstream,data,false);
        });
        upstream.on('message',(data,binary)=>{
          if(access&&!binary){try{if(JSON.parse(data).type?.startsWith('gateway.')){close(1008);return;}}catch{}}
          forward(client,data,binary);
        });
        client.on('error',()=>close());upstream.on('error',()=>close());
        client.on('close',()=>{close(1000);cleanup();});upstream.on('close',()=>{close(1000);cleanup();});
      });
    }catch{if(!upgraded){upstream?.terminate();reject(socket,502);}}
    finally{handshakeFinished=true;clearTimeout(timer);pending.delete(controller);socket.off('close',disconnected);if(!upgraded)upstream?.terminate();if(reserved&&!upgraded)owners.delete(owner);if(accessLease&&!upgraded)void controlStore.release(accessLease.id,owner).catch(()=>{});}
  });
  return {server,shutdown(){
    if(shutdownPromise)return shutdownPromise;
    stopping=true;handleResponse.drain();
    for(const [c,socket] of pending){c.abort();socket.destroy();}
    shutdownPromise=(async()=>{
      const httpClosed=new Promise(resolve=>server.close(resolve));
      let resolvePairs;
      const pairsClosed=new Promise(resolve=>{resolvePairs=resolve;if(!pairs.size)resolve();else drainWaiters.add(resolve);});
      let timer;
      const deadline=new Promise(resolve=>{timer=setTimeout(resolve,shutdownMs);});
      await Promise.race([Promise.all([httpClosed,pairsClosed]),deadline]);
      clearTimeout(timer);drainWaiters.delete(resolvePairs);
      handleResponse.shutdown();
      for(const p of pairs){p.client.terminate();p.upstream.terminate();}
      server.closeAllConnections();await httpClosed;
      await new Promise(resolve=>wss.close(resolve));
    })();return shutdownPromise;
  }};
}
