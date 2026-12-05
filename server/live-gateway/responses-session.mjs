import {createGetDayResponsesBackend} from './get-day.mjs'

// Normal ten-minute conversations: ample readback/reasoning room over a24KB tool envelope,
// and hundreds of exchanges without unbounded replay memory. These are safety ceilings,
// not allocation targets, billing guarantees or a promise every entry fits.
export const NORMAL_RESPONSES_LIMITS=Object.freeze({maxResponses:512,maxOutputTokens:32768})

export function createDaySelection({rpc,context,deadline,observe=()=>{},verification,acknowledgement,dateContext,limits=NORMAL_RESPONSES_LIMITS}) {
    const clock=dateContext?{...dateContext,initial:dateContext.snapshot()}:undefined
    context=clock?.initial.context??context
    const backend=createGetDayResponsesBackend({rpc,dateContext:context,observe,...limits,clockContext:clock,reasoning:{effort:'low'},verifyTool:verification?.verifyTool,verifyResponse:verification?.verifyResponse})
    return {backend,deadline,observeControl:metadata=>observe({stage:'call_control',...metadata}),
      acknowledgement,
      configure(payload){
        const result=backend.configure(payload)
        result.session.instructions=result.session.instructions.replace(/^Backend tools:.*$/m,'Backend tools: exactly get_day, a read-only saved daily journal record for one resolved date. No topic, month, transcript or findings tools are available.')
        result.session.instructions+='\nDelegate saved-journal date requests and corrections to the Responses backend. Do not answer from assumed journal history. '+context
        return result
      }}
}
