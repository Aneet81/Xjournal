import {voiceDateContext} from './voice-date-context.mjs'
import {createDaySelection} from './responses-session.mjs'
export function responsesActivation({rpc,enabled=false,now=Date.now,observe=()=>{}}) {
  return ({responses})=>{
    if(!enabled)throw Error('Responses voice disabled')
    if(!responses||responses.version!==1||typeof responses.timeZone!=='string'||responses.timeZone.length>128||Object.keys(responses).some(k=>!['version','timeZone'].includes(k)))throw Error('Responses-capable app required')
    const dateContext=voiceDateContext(responses.timeZone,{now})
    return createDaySelection({rpc,context:dateContext.snapshot().context,observe,deadline:Infinity,dateContext,acknowledgement:{version:1,type:'responses'}})
  }
}

export const voiceObserver=write=>metadata=>write(JSON.stringify({...metadata,component:'responses_voice'})+'\n')
