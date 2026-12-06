import {randomUUID,createHash} from 'node:crypto'
import {openAIHeaders} from '../../supabase/functions/_shared/openai-project.mjs'
import {readBounded} from '../../supabase/functions/_shared/http.mjs'

const sdp=value=>typeof value==='string'&&/^v=0\r?\n/.test(value)&&/^m=audio [1-9]\d* /m.test(value)&&!value.includes('\0')
export function createCallSupervisor({rpc,key,attach,fetcher=fetch,id=randomUUID(),kind='supervisor',hostGroup,closeMs=15000,deadlineClock={now:Date.now,setTimeout,clearTimeout},responsesBackend,selectResponsesPilot=()=>null,selectResponses}={}) {
 const active=new Map(),preparing=new Set();let draining=false
 const identity=c=>({p_owner:c.user_id,p_talk:c.talk_id,p_claim:c.claim})
 const update=(c,action,extra={},signal)=>rpc('update_journal_call',{...identity(c),p_action:action,...extra},signal)
 function monitor(c,firstPeer) {
  let budgetTimer
  const identityKey=c.user_id+':'+c.talk_id
  let peer=firstPeer,confirmed=false,resolveFinal,closing,disposed=false,terminal,saving=false
  const final=new Promise(resolve=>resolveFinal=resolve)
  const dispose=()=>{if(disposed)return;disposed=true;deadlineClock.clearTimeout(budgetTimer);peer?.dispose();active.delete(identityKey)}
  const persistTerminal=async()=>{
   if(!terminal||saving||disposed)return
   saving=true
   try {
    const saved=await rpc('record_journal_call_terminal',{p_owner:c.user_id,p_talk:c.talk_id,p_provider:c.provider_id,p_setup:c.setup_claim,...terminal})
    // False means this immutable provider record was removed/replaced, never permission to recreate it.
    confirmed=saved===true;resolveFinal(confirmed);dispose()
   }catch{/* Keep sanitized terminal metadata in the monitor; tick/close retry persistence. */}
   finally{saving=false}
  }
  let usageSaving=false,pendingUsage
  const recordUsage=seconds=>{
   pendingUsage=Math.max(pendingUsage??0,seconds)
   if(usageSaving)return
   usageSaving=true
   void (async()=>{
    try {
     while(pendingUsage!==undefined&&!terminal&&!disposed){
      const seconds=pendingUsage;pendingUsage=undefined
      await update(c,'usage',{p_seconds:seconds})
     }
    }catch{if(!disposed&&!terminal)void close()}
    finally{usageSaving=false}
   })()
  }
  const control=(event,extra={})=>{try{c.observeControl?.({event,talkID:c.talk_id,providerID:c.provider_id,at:deadlineClock.now(),...extra})}catch{/* Passive private pilot metadata cannot affect closure. */}}
  const observe=channel=>{void (async()=>{
   try {
    for await(const event of channel.events) {
     if(event.sessionID!==c.provider_id)continue
     if(event.type==='session.closed') {
      control('terminal_received');terminal=event.seconds===undefined?{}:{p_seconds:event.seconds};pendingUsage=undefined
      channel.dispose();await persistTerminal();return
     }
     if(event.type==='session.usage.updated'&&event.seconds!==undefined)recordUsage(event.seconds)
    }
   }catch{/* Metadata/control failure uses the same unconfirmed close path. */}
   if(!confirmed&&!disposed)void close('sideband')
  })()}
  const close=(trigger='control')=>disposed?Promise.resolve(confirmed):closing??=(async()=>{
   control('close_started',{trigger})
   const controller=new AbortController(),signal=controller.signal
   let timer,retry
   const timeout=new Promise(resolve=>{timer=setTimeout(()=>{controller.abort();resolve()},closeMs)})
   peer?.stopResponses?.()
   // Bookkeeping cannot delay the provider close; abort it at the same attempt deadline.
   void update(c,'closing',{},signal).catch(()=>false)
   const attempt=(async()=>{
    if(terminal){await persistTerminal();return final}
    try {
     if(!peer)throw Error('Sideband unavailable')
     await peer.closeSession({signal});control('close_write_accepted')
    }catch {
     if(signal.aborted||disposed||terminal)return
     peer?.dispose()
     const replacement=await attach(c.provider_id,key,{signal})
     // A late attach must never revive a timed-out/disposed monitor.
     if(signal.aborted||disposed||terminal){replacement.dispose();return}
     peer=replacement;observe(peer);await peer.closeSession({signal});control('close_write_accepted')
    }
    return final
   })()
   try {
    retry=setInterval(()=>{void persistTerminal()},250)
    await Promise.race([attempt,timeout])
   }catch{/* Keep unknown outcomes durable; never recreate a call. */}
   finally{clearTimeout(timer);clearInterval(retry);controller.abort()}
   if(!confirmed&&!terminal)void update(c,'unknown').catch(()=>false)
   if(!terminal||confirmed)dispose()
   return confirmed
  })()
  const record={c,identityKey,close,dispose,async tick(){
   if(terminal){await persistTerminal();return}
   try {
    const state=await rpc('journal_call_state',identity(c))
    if(state?.state==='closed'){dispose();return}
    if(!state?.valid||state.state==='closing'||await update(c,'touch')!==true)await close()
   }catch{await close()}
  }}
  active.set(identityKey,record);if(peer)observe(peer)
  if(c.voice_deadline)budgetTimer=deadlineClock.setTimeout(()=>{void close('deadline')},Math.max(0,Date.parse(c.voice_deadline)-deadlineClock.now()))
  return record
 }
 async function prepareSetup({grant,talkID,payload,clientLease=false,pilot,responses}, track) {
  if(draining||kind!=='supervisor')throw Error('Call admission paused')
  const selected=selectResponses?selectResponses({grant,talkID,responses}):selectResponsesPilot({grant,talkID,pilot})
  if(pilot&&!selected)throw Error('Pilot unavailable')
  const backend=selected?.backend??responsesBackend
  if(selected)payload=selected.configure(payload)
  else if(backend)payload=backend.configure(payload)
  const c=await rpc('begin_journal_call',{p_owner:grant.owner,p_talk:talkID,p_session:grant.sessionID,p_consent:grant.consentID,
   p_controller:id,p_hash:createHash('sha256').update(JSON.stringify(payload)).digest('hex'),p_client_lease:clientLease})
  if(!c)throw Error('Call identity already reserved')
  if(typeof c.voice_reservation!=='string'||!Number.isFinite(Date.parse(c.voice_deadline))||Date.parse(c.voice_deadline)<=deadlineClock.now()){
   await update(c,'rejected');throw Error('Voice allowance was not reserved')
  }
  let known,tracking
  try {
   if(selected&&selected.deadline<=deadlineClock.now()){
    await update(c,'rejected');throw Error('Pilot window expired')
   }
   const signal=AbortSignal.timeout(20000)
   const r=await fetcher('https://api.openai.com/v1/live/sessions',{method:'POST',redirect:'error',signal,
    headers:{...openAIHeaders(key),'Content-Type':'application/json'},body:JSON.stringify(payload)})
   if(r.status!==201){await r.body?.cancel().catch(()=>{});await update(c,'rejected');throw Error('Call setup rejected')}
   const answer=JSON.parse(await readBounded(r.body,signal,65536))
   const provider=answer.session?.id
   if(typeof provider!=='string'||!/^[A-Za-z0-9_-]{1,256}$/.test(provider))throw Error('Unknown provider call')
   known={...c,provider_id:provider,...(selected?.observeControl?{observeControl:selected.observeControl}:{}),...(selected?{voice_deadline:new Date(Math.min(Date.parse(c.voice_deadline),selected.deadline)).toISOString()}: {})}
   if(await update(c,'provider',{p_provider:provider})!==true)throw Error('Call state unavailable')
   const options=backend?.attachOptions({owner:c.user_id,talkID:c.talk_id,sessionID:c.session_id,
    consentID:c.consent_id,providerID:provider,claim:c.claim},async()=>{
     if(draining)return false
     const state=await rpc('journal_call_state',identity(c))
     return state?.valid===true&&state.state==='open'
    })
   const peer=await attach(provider,key,options)
   tracking=track(known,peer)
   if(draining||answer.transport?.type!=='webrtc'||!sdp(answer.transport.sdp)||await update(c,'open')!==true)throw Error('Call control unavailable')
   if(await peer.activateResponses?.()===false||draining)throw Error('Responses activation unavailable')
   return {session:{id:provider},transport:answer.transport,supervised:true,...(selectResponses?{responses:selected.acknowledgement}:selected?{responsesPilot:selected.acknowledgement}: {})}
  }catch{
   if(known){
    if(!tracking)try{tracking=track(known,await attach(known.provider_id,key))}catch{}
    if(tracking)await tracking.close()
   }
   await update(c,'unknown').catch(()=>false)
   throw Error('Call setup unavailable; reserved state retained')
  }
 }
 async function setup(input) {
  // A setup can already have a monitor before its HTTP response is ready.
  // Count the union so that each call holds one slot throughout both lifetimes.
  const untracked=[...preparing].filter(slot=>!slot.monitor||active.get(slot.monitor.identityKey)!==slot.monitor).length
  if(draining||active.size+untracked>=16)throw Error('Call capacity unavailable')
  const slot={monitor:null}
  preparing.add(slot)
  try{return await prepareSetup(input,(call,peer)=>slot.monitor=monitor(call,peer))}
  finally{preparing.delete(slot)}
 }
 async function tick() {
  await rpc('touch_journal_service',{p_id:id,p_kind:kind,p_host:hostGroup})
  await Promise.allSettled([...active.values()].map(c=>c.tick()))
  if(kind==='watchdog') {
   const c=await rpc('claim_orphan_journal_call',{p_controller:id})
   if(c?.provider_id) {
    try{await monitor(c,null).close()}
    catch{await update(c,'unknown').catch(()=>false)}
   }
  }
 }
 return {id,setup,tick,get activeCount(){return active.size},
  closeTalk(owner,talk){return active.get(owner+':'+talk)?.close()},
  async shutdown(){
   draining=true
   // A graceful stop must not discard a known terminal fact during a database outage.
   while(preparing.size>0)await new Promise(resolve=>setTimeout(resolve,100))
   await Promise.allSettled([...active.values()].map(c=>c.close()))
   while(active.size){
    await Promise.allSettled([...active.values()].map(c=>c.tick()))
    if(active.size)await new Promise(resolve=>setTimeout(resolve,250))
   }
  },
 }
}
