import {dateContextSync} from './date-context-sync.mjs'
import {randomUUID, createHash} from 'node:crypto'

const identifier = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,256}$/.test(value)
const bytes = value => Buffer.byteLength(value, 'utf8')
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value)

// Trusted construction only. No environment switch, HTTP parameter, database reader or default tool.
export function createLiveResponsesBackend({model, instructions, tools = [], maxOutputTokens = 1024, observe = () => {}, maxResponses = 64, verifyTool, verifyResponse,dateContext,reasoning}) {
  if ([verifyTool,verifyResponse].some(value=>value!==undefined&&typeof value!=='function') || !identifier(model) || typeof instructions !== 'string' || !instructions.trim() || bytes(instructions) > 16000 ||
      !Number.isInteger(maxResponses)||maxResponses<1||maxResponses>512||!Number.isInteger(maxOutputTokens) || maxOutputTokens < 16 || maxOutputTokens > 32768 || !Array.isArray(tools) || tools.length > 8) {
    throw Error('Invalid Responses backend configuration')
  }
  const registry = new Map()
  for (const tool of tools) {
    const definition = structuredClone(tool.definition)
    if (!object(definition) || definition.type !== 'function' || !identifier(definition.name) ||
        definition.strict !== true || definition.parameters?.type !== 'object' ||
        definition.parameters.additionalProperties !== false || typeof tool.validate !== 'function' ||
        typeof tool.execute !== 'function' || registry.has(definition.name) || bytes(JSON.stringify(definition)) > 8192) {
      throw Error('Invalid Responses tool registration')
    }
    registry.set(definition.name, {definition, validate: tool.validate, execute: tool.execute})
  }
  const initialClock=dateContext?.initial??dateContext?.snapshot()
  const delegation = {type: 'responses', responses: {model, instructions:instructions+(initialClock?'\n'+initialClock.context:''), max_output_tokens: maxOutputTokens,...(reasoning?{reasoning}:{}),
    tools: [...registry.values()].map(tool => tool.definition), tool_choice: tools.length ? 'auto' : 'none', parallel_tool_calls: false}}
  return Object.freeze({
    configure(payload) {
      if (!object(payload?.session)) throw Error('Missing Live session configuration')
      return {...payload, session: {...payload.session, delegation: structuredClone(delegation)}}
    },
    attachOptions(binding, authorize) {
      return {responses: {binding: Object.freeze({...binding}), authorize, tools: registry, observe, maxResponses, verifyTool, verifyResponse,dateContext:dateContext?{...dateContext,initialKey:initialClock.key,instructions:context=>instructions+'\n'+context}:undefined}}
    },
  })
}

// Per-socket bounded state, deliberately not recoverable across disconnect/process loss.
// Any protocol/transport uncertainty terminates this socket so the existing supervisor closes the call.
export function createResponsesToolSession({binding, authorize, tools, send, fail, timeoutMs = 15000, maxResponses = 64, observe = () => {}, verifyTool, verifyResponse,dateContext}) {
  if (!object(binding) || !['owner', 'talkID', 'sessionID', 'consentID', 'providerID', 'claim'].every(key => identifier(binding[key])) ||
      typeof authorize !== 'function' || !(tools instanceof Map) || typeof send !== 'function' || typeof fail !== 'function' ||
      !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60000 ||
      !Number.isInteger(maxResponses) || maxResponses < 1 || maxResponses > 512) {
    throw Error('Invalid Responses session binding')
  }
  binding = Object.freeze({...binding})
  const responses = new Map(), delegations = new Map(), origins = new Map(), calls = new Map(), pending = new Map()
  const controller = new AbortController()
  let active = false, stopped = false
  const anchors=new Map()
  const clock=dateContext?dateContextSync({source:dateContext,send,authorize:()=>permitted(),observe:metadata=>note(metadata.stage)}):null
  const note = (stage, response, call, status) => {
    try { observe({stage, providerID:binding.providerID,talkID:binding.talkID,
      ...(response?{responseID:response.id,delegationID:response.delegation}:{}),...(call?{callID:call.id}:{}),
      ...(status?{status}: {})}) } catch { /* Diagnostics never control the call. */ }
  }
  const stop = () => {
    if (stopped) return
    stopped = true; controller.abort();clock?.stop();anchors.clear()
    for (const timer of pending.values()) clearTimeout(timer)
    for (const response of responses.values()) {clearTimeout(response.timer); response.calls.clear()}
    responses.clear(); delegations.clear(); origins.clear(); calls.clear(); pending.clear()
  }
  const fatal = () => {if (!stopped) {stop(); fail()}}
  let notice
  const boundedFailure = reason => {
    if(stopped)return
    note('backend_limit_reached',null,null,reason)
    stop() // Abort work first; no retry of paid generation.
    const kind=reason==='response_limit'?'responses':reason==='output_limit'?'output':'incomplete'
    const id='journal_backend_limit_'+kind+'_'+randomUUID()
    let timer
    const finish=()=>{if(!notice)return;notice=null;clearTimeout(timer);fail()}
    notice={id,finish,cancel(){clearTimeout(timer);notice=null}}
    timer=setTimeout(finish,1000)
    void send({type:'session.commentary.append',event_id:id,delegation_id:null,
      content:reason==='response_limit'?'The backend reached this conversation’s response safety limit and cannot finish the request. This does not erase saved work.':reason==='output_limit'?'The backend could not finish this answer within its output limit. Any partial reading is incomplete. This does not erase saved work.':'The backend could not finish this answer. Any partial reading is incomplete. This does not erase saved work.'}).catch(finish)
  }
  const permitted = async () => {
    if (stopped || !active) return false
    const allowed = await authorize(binding, controller.signal)
    if (stopped) return false
    if (allowed !== true) {fatal(); return false}
    return true
  }
  async function run(response) {
    if (response.running || response.finished || !active || stopped || !response.completed) return
    response.running = true
    try {
      for (const call of response.calls.values()) {
        if (!await permitted() || stopped) return
        const tool = tools.get(call.name)
        note('tool_requested',response,call)
        let output, args
        if(clock){
          let ready=clock.snapshot().ready
          if(!ready){ready=await clock.refresh();if(!await permitted()||stopped)return}
          const anchor=anchors.get(response.delegation)
          if(!ready||!anchor?.ready){
            const latest=clock.snapshot()
            output={status:'unavailable',reason:ready?'date_context_updated':'date_context_unavailable',currentLocalDate:latest.key,timeZone:latest.timeZone,readPerformed:false}
          }
        }
        if (!output&&!tool) output = {status: 'unsupported_tool'}
        else if(!output) {
          try {args = JSON.parse(call.arguments)} catch {output = {status: 'invalid_arguments'}}
          if (!output && (!object(args) || tool.validate(args) !== true)) output = {status: 'invalid_arguments'}
          if (!output) {
            try {output = await tool.execute(args, {binding, signal: controller.signal})}
            catch {output = {status: 'tool_failed'}}
          }
        }
        if (!await permitted() || stopped) return
        note('tool_result',response,call,['found','not_found','access_denied','unavailable','too_large','cancelled','invalid_arguments'].includes(output?.status)?output.status:'other')
        const serialized = JSON.stringify(output)
        if (typeof serialized !== 'string' || bytes(serialized) > 32768) throw Error('Invalid tool output')
        try { verifyTool?.({binding,responseID:response.id,delegationID:response.delegation,callID:call.id,tool:call.name,arguments:args,serialized}) } catch { /* Optional private verification never changes the serialized result. */ }
        await send({type: 'response.item.create', event_id: randomUUID(),
          item: {type: 'function_call_output', call_id: call.id, output: serialized}})
        note('tool_result_sent',response,call)
      }
      if (response.calls.size) {
        if (!await permitted() || stopped) return
        if(clock){
          if(!clock.snapshot().ready){await clock.refresh();if(!await permitted()||stopped)return}
          const anchor=anchors.get(response.delegation),latest=clock.snapshot()
          if(!anchor?.ready)anchors.set(response.delegation,latest)
          else if(anchor.key!==latest.key){
            await send({type:'response.item.create',event_id:randomUUID(),item:{type:'message',role:'developer',content:[{type:'input_text',text:`This request began on local calendar date ${anchor.key}. Preserve its resolved absolute dates; current clock updates apply to new requests.`}]}})
            if(!await permitted()||stopped)return
          }
        }
        response.continuing = true
        await send({type: 'response.create', event_id: randomUUID()})
        note('continuation_sent',response)
      }
      response.finished = true
      // A successful send is not provider acceptance. Bound the wait for continuation too.
      if (!response.continuing) clearTimeout(response.timer)
      // Keep only bounded identity fingerprints for replay detection, never result contents.
      for (const call of response.calls.values()) {delete call.arguments}
    } catch {fatal()}
  }
  function receive(event) {
    if(notice&&event.type==='session.commentary.appended'&&event.client_event_id===notice.id){note('backend_limit_notice_accepted');notice.finish();return}
    if (stopped) return
    if(clock?.receive(event))return
    try {
      if (event.type === 'session.delegation.created') {
        const d = event.delegation
        if (d?.target !== 'responses') return
        if (!identifier(d.id) || !identifier(d.response_id)) throw Error('Invalid delegation')
        if (delegations.has(d.id)) {
          if (origins.get(d.id) !== d.response_id) throw Error('Conflicting delegation')
          return
        }
        // response.create has no delegation selector. Never interleave two backend workflows.
        for (const id of delegations.values()) {
          const previous = responses.get(id)
          if (!previous?.finished || previous.continuing) throw Error('Overlapping delegation')
        }
        if (delegations.size >= maxResponses) {boundedFailure('response_limit');return}
        if(clock){anchors.set(d.id,clock.snapshot());void clock.refresh()}
        delegations.set(d.id, d.response_id); origins.set(d.id, d.response_id)
        pending.set(d.id, setTimeout(fatal, timeoutMs))
        return
      }
      if (event.type === 'error') {fatal(); return}
      if (event.type !== 'response.event') return
      const e = event.event, delegation = event.delegation_id
      if (!object(e) || !identifier(delegation) || !delegations.has(delegation)) throw Error('Unbound response')
      if (e.type === 'error') {fatal(); return}
      if(['response.output_text.delta','response.reasoning_summary_text.delta','response.reasoning_text.delta','response.output_item.added'].includes(e.type)){
        const progress=responses.get(e.response_id)
        if(progress&&progress.delegation===delegation&&!progress.completed){clearTimeout(progress.timer);progress.timer=setTimeout(fatal,timeoutMs)}
        return
      }
      if (!['response.created', 'response.output_item.done', 'response.completed', 'response.failed', 'response.cancelled', 'response.incomplete'].includes(e.type)) return
      const id = e.response?.id ?? e.response_id ?? delegations.get(delegation)
      if (!identifier(id)) throw Error('Wrong response identity')
      if (e.type === 'response.created') {
        if (responses.has(id)) {
          if (responses.get(id).delegation !== delegation) throw Error('Wrong delegation')
          return
        }
        const previousID = delegations.get(delegation)
        if (previousID !== id && !responses.get(previousID)?.continuing) throw Error('Unexpected continuation')
        const previous = responses.get(previousID)
        if (previous) {previous.continuing = false; clearTimeout(previous.timer)}
        clearTimeout(pending.get(delegation)); pending.delete(delegation)
        if (responses.size >= maxResponses) {boundedFailure('response_limit');return}
        delegations.set(delegation, id)
        const response = {id, delegation, calls: new Map(), completed: false, finished: false, running: false}
        response.timer = setTimeout(fatal, timeoutMs)
        responses.set(id, response)
        note('response_created',response)
        return
      }
      const response = responses.get(id)
      if (!response || response.delegation !== delegation) throw Error('Unknown response')
      if(e.type==='response.incomplete'){boundedFailure(e.response?.incomplete_details?.reason==='max_output_tokens'?'output_limit':'response_incomplete');return}
      if (['response.failed', 'response.cancelled'].includes(e.type)) {fatal(); return}
      if (e.type === 'response.output_item.done') {
        if (e.item?.type !== 'function_call') return
        const item = e.item
        if (!identifier(item.call_id) || !identifier(item.name) || typeof item.arguments !== 'string' || bytes(item.arguments) > 8192 ||
            (item.status !== undefined && item.status !== 'completed')) throw Error('Invalid function call')
        const fingerprint = createHash('sha256').update(JSON.stringify([item.name, item.arguments])).digest('hex')
        const prior = calls.get(item.call_id)
        if (prior) {
          if (prior.delegation !== delegation || prior.fingerprint !== fingerprint ||
              (e.response_id && prior.responseID !== e.response_id)) throw Error('Conflicting function call')
          return
        }
        if (response.completed || response.calls.size >= 8) throw Error('Unexpected function call')
        calls.set(item.call_id, {delegation, responseID: id, fingerprint})
        response.calls.set(item.call_id, {id: item.call_id, name: item.name, arguments: item.arguments, fingerprint})
      } else if (e.type === 'response.completed') {
        try { verifyResponse?.({binding,responseID:response.id,delegationID:response.delegation,response:e.response}) } catch { /* Private inspection never controls model continuation. */ }
        note('response_completed',response)
        response.completed = true
        void run(response)
      }
    } catch {fatal()}
  }
  return {
    receive,
    activate() {if(stopped)return false;active=true;clock?.start();for(const response of responses.values())void run(response);return clock?clock.refresh():true},
    stop(){notice?.cancel();stop()},
  }
}
