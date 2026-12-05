import {createGetDayResponsesBackend} from './get-day.mjs'
import {pilotVerification} from './pilot-verification.mjs'
const uuid=value=>typeof value==='string'&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value)

// A trusted operator configuration, not a client-selected account/model/service URL.
export function responsesPilotSelector(value,{rpc,now=Date.now,observe=()=>{}}) {
  if(!value)return ()=>null
  let config
  try{config=JSON.parse(value)}catch{throw Error('Invalid Responses pilot configuration')}
  if(!config||!['owner','sessionID','talkID'].every(k=>uuid(config[k]))||
    !Number.isFinite(Date.parse(config.expiresAt))||typeof config.timeZone!=='string')throw Error('Invalid Responses pilot configuration')
  try{new Intl.DateTimeFormat('en-CA',{timeZone:config.timeZone}).format(new Date(now()))}catch{throw Error('Invalid pilot timezone')}
  const maxCallSeconds=config.maxCallSeconds===undefined?480:config.maxCallSeconds
  if(!Number.isInteger(maxCallSeconds)||maxCallSeconds<30||maxCallSeconds>480)throw Error('Invalid pilot call limit')
  const verification=pilotVerification(config.verification,observe)
  config=Object.freeze({...config})
  return ({grant,talkID,pilot})=>{
    if(!pilot)return null
    if(pilot.version!==1||pilot.id?.toLowerCase()!==config.talkID.toLowerCase()||talkID?.toLowerCase()!==config.talkID.toLowerCase()||
      grant.owner?.toLowerCase()!==config.owner.toLowerCase()||grant.sessionID?.toLowerCase()!==config.sessionID.toLowerCase()||
      pilot.timeZone!==config.timeZone||now()>=Date.parse(config.expiresAt))throw Error('Pilot not admitted')
    const formatter=new Intl.DateTimeFormat('en-CA',{timeZone:config.timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
    const localDate=formatter.format(new Date(now()))
    const deadline=Math.min(now()+maxCallSeconds*1000,Date.parse(config.expiresAt))
    if(formatter.format(new Date(deadline))!==localDate)throw Error('Pilot window crosses local midnight')
    const context=`Trusted current local calendar date: ${localDate}. Time zone: ${config.timeZone}. Resolve yesterday by calendar arithmetic in this zone. A month/day without a year uses the selected historical year, otherwise the current local year. Clarify ambiguous numeric dates.`
    const backend=createGetDayResponsesBackend({rpc,dateContext:context,observe,maxResponses:16,maxOutputTokens:512,verifyTool:verification?.verifyTool,verifyResponse:verification?.verifyResponse})
    return {backend,deadline,observeControl:metadata=>observe({stage:'call_control',...metadata}),
      acknowledgement:{version:1,id:config.talkID.toLowerCase()},
      configure(payload){
        const result=backend.configure(payload)
        result.session.instructions=result.session.instructions.replace(/^Backend tools:.*$/m,'Backend tools: exactly get_day, a read-only saved daily journal record for one resolved date. No topic, month, transcript or findings tools are available in this pilot.')
        result.session.instructions+='\nDelegate saved-journal date requests and corrections to the Responses backend. Do not answer from assumed journal history. '+context
        return result
      }}
  }
}
