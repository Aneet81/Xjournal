import {createDaySelection} from './responses-session.mjs'
export function responsesActivation({rpc,enabled=false,now=Date.now,observe=()=>{}}) {
  return ({responses})=>{
    if(!enabled)throw Error('Responses voice disabled')
    if(!responses||responses.version!==1||typeof responses.timeZone!=='string'||responses.timeZone.length>128||Object.keys(responses).some(k=>!['version','timeZone'].includes(k)))throw Error('Responses-capable app required')
    const formatter=new Intl.DateTimeFormat('en-CA',{timeZone:responses.timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
    const date=(at=now())=>formatter.format(new Date(at))
    const startDate=date()
    let low=now(),high=low+27*60*60*1000
    while(high-low>1){const middle=Math.floor((low+high)/2);if(date(middle)===startDate)low=middle;else high=middle}
    const context=`Trusted current local calendar date: ${startDate}. Time zone: ${responses.timeZone}. Resolve yesterday by calendar arithmetic. A month/day without a year uses the selected historical year, otherwise the current local year. Clarify ambiguous numeric dates. If a tool reports date_context_expired, ask the user to start a new conversation to refresh the date; do not guess or reuse prior records.`
    return createDaySelection({rpc,context,observe,deadline:high,isDateContextCurrent:()=>date()===startDate,acknowledgement:{version:1,type:'responses'}})
  }
}

export const voiceObserver=write=>metadata=>write(JSON.stringify({...metadata,component:'responses_voice'})+'\n')
