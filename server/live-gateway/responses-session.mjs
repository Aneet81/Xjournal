import {createGetDayResponsesBackend} from './get-day.mjs'

export function createDaySelection({rpc,context,deadline,observe=()=>{},verification,acknowledgement,isDateContextCurrent}) {
    const backend=createGetDayResponsesBackend({rpc,dateContext:context,observe,maxResponses:16,maxOutputTokens:512,verifyTool:verification?.verifyTool,verifyResponse:verification?.verifyResponse,isDateContextCurrent})
    return {backend,deadline,observeControl:metadata=>observe({stage:'call_control',...metadata}),
      acknowledgement,
      configure(payload){
        const result=backend.configure(payload)
        result.session.instructions=result.session.instructions.replace(/^Backend tools:.*$/m,'Backend tools: exactly get_day, a read-only saved daily journal record for one resolved date. No topic, month, transcript or findings tools are available.')
        result.session.instructions+='\nDelegate saved-journal date requests and corrections to the Responses backend. Do not answer from assumed journal history. '+context
        return result
      }}
}
