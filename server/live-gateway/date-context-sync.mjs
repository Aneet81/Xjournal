import {randomUUID} from 'node:crypto'

// Two supported updates on the existing sideband; no model request or new tool.
export function dateContextSync({source,send,authorize,observe=()=>{},timeoutMs=2000}) {
 let applied=source.initialKey??source.snapshot().key,updating,rollover,stopped=false
 const commands=new Map()
 const snapshot=()=>{const value=source.snapshot();return {...value,ready:applied===value.key&&!updating}}
 function schedule(){
  clearTimeout(rollover);if(stopped)return
  const next=source.snapshot(),delay=applied!==null&&applied!==next.key?1:next.delay
  rollover=setTimeout(()=>{void refresh().finally(schedule)},delay)
 }
 async function refresh(){
  if(stopped)return false
  if(updating)return updating.promise
  const next=source.snapshot()
  if(applied===next.key)return true
  let resolve
  const state={key:next.key,promise:new Promise(r=>resolve=r),remaining:2,finish(ok){
   if(updating!==state)return
   clearTimeout(state.timer);updating=undefined;applied=ok?next.key:null
   try{observe({stage:ok?'date_context_updated':'date_context_unavailable'})}catch{/* Private metadata never controls updates. */}
   resolve(ok)
  }}
  updating=state
  state.timer=setTimeout(()=>state.finish(false),timeoutMs)
  void (async()=>{
   if(!await authorize()){state.finish(false);return}
   if(stopped||updating!==state)return
   for(const event of [
    {type:'session.update',session:{delegation:{type:'responses',responses:{instructions:source.instructions(next.context)}}}},
    {type:'session.instructions.append',delegation_id:null,content:next.context},
   ]){
    if(stopped||updating!==state)return
    const id=randomUUID();commands.set(id,{state,type:event.type})
    await send({...event,event_id:id})
   }
  })().catch(()=>state.finish(false))
  return state.promise
 }
 return {snapshot,refresh,start(){void refresh().finally(schedule)},stop(){stopped=true;clearTimeout(rollover);updating?.finish(false);commands.clear()},
  receive(event){
   const id=event.client_event_id??event.error?.client_event_id,command=commands.get(id)
   if(!command)return false
   if(event.type==='error'){
    // session.updated does not promise async validation success.
    applied=null;command.state.finish(false);return true
   }
   const expected=command.type==='session.update'?'session.updated':'session.instructions.appended'
   if(event.type===expected&&!command.acked){command.acked=true;if(--command.state.remaining===0)command.state.finish(true)}
   return true
  },
 }
}
