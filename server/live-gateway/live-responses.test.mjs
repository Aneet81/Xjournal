import test from 'node:test'
import assert from 'node:assert/strict'
import {once} from 'node:events'
import {WebSocketServer, WebSocket} from 'ws'
import {createLiveResponsesBackend, createResponsesToolSession} from './live-responses.mjs'
import {attachSideband} from './service-sideband.mjs'
import {createCallSupervisor} from './call-supervisor.mjs'
import {responsesPilotSelector} from './responses-pilot.mjs'

const binding = Object.freeze({owner:'11111111-1111-4111-8111-111111111111',talkID:'22222222-2222-4222-8222-222222222222',
  sessionID:'33333333-3333-4333-8333-333333333333',consentID:'44444444-4444-4444-8444-444444444444',
  providerID:'live_synthetic',claim:'55555555-5555-4555-8555-555555555555'})
const definition = {type:'function',name:'synthetic_echo',description:'Local test fixture only.',strict:true,
  parameters:{type:'object',properties:{value:{type:'string'}},required:['value'],additionalProperties:false}}
const tool = (execute = async args => ({status:'ok',value:args.value})) => ({definition,
  validate:args=>Object.keys(args).length===1&&typeof args.value==='string',execute})
const backend = tools => createLiveResponsesBackend({model:'gpt-6-luna',instructions:'Synthetic test instructions.',tools})
const delegation = (d='delegation_1',r='response_1') => ({type:'session.delegation.created',delegation:{id:d,target:'responses',response_id:r}})
const envelope = (event,d='delegation_1') => ({type:'response.event',delegation_id:d,event})
const created = (r='response_1',d='delegation_1') => envelope({type:'response.created',response:{id:r}},d)
const completed = (r='response_1',d='delegation_1') => envelope({type:'response.completed',response:{id:r,output:[]}},d)
const call = ({id='call_1',name='synthetic_echo',args='{"value":"hello"}',r='response_1',d='delegation_1'}={}) =>
  envelope({type:'response.output_item.done',...(r==='response_1'?{}:{response_id:r}),item:{type:'function_call',call_id:id,name,arguments:args}},d)
const turn = f => {f.receive(delegation());f.receive(created());f.receive(call());f.receive(completed())}
const flush = () => new Promise(resolve=>setImmediate(resolve))
const deferred = () => {let resolve;const promise=new Promise(r=>resolve=r);return {promise,resolve}}
function fixture({tools=[tool()],authorize=async()=>true,send,timeoutMs=1000,maxResponses,observe,verifyTool,verifyResponse}={}) {
  const sent=[];let failed=0
  const options=backend(tools).attachOptions(binding,authorize).responses
  const session=createResponsesToolSession({...options,timeoutMs,maxResponses,observe,verifyTool,verifyResponse,send:send??(async event=>{sent.push(event)}),fail:()=>failed++})
  return {...session,sent,get failed(){return failed}}
}

test('configuration is explicit, copied and overrides only delegation; default tools are empty',()=>{
  const payload={transport:{type:'webrtc',sdp:'synthetic'},session:{model:'gpt-live-1',store:false,audio:{output:{voice:'meridian'}},
    instructions:'Existing opening',input:[{role:'developer',content:'Existing context'}],delegation:{type:'client'},client:{unchanged:true}}}
  const b=backend(),configured=b.configure(payload)
  assert.deepEqual({...configured.session,delegation:payload.session.delegation},payload.session)
  assert.deepEqual(configured.transport,payload.transport)
  assert.deepEqual(configured.session.delegation.responses.tools,[])
  assert.equal(configured.session.delegation.responses.tool_choice,'none')
  configured.session.delegation.responses.tools.push(definition)
  assert.deepEqual(b.configure(payload).session.delegation.responses.tools,[])
  assert.equal(payload.session.delegation.type,'client')
  assert.throws(()=>backend([tool(),tool()]))
  assert.throws(()=>createLiveResponsesBackend({model:'',instructions:'test'}))
})

test('pilot trace exposes only fixed metadata, never arguments, journal results or raw errors',async()=>{
  const observations=[]
  const f=fixture({observe:e=>observations.push(e),tools:[tool(async()=>({status:'found',journal:'PRIVATE_JOURNAL_SENTINEL'}))]})
  try {
    f.activate();turn(f);await flush()
    assert.ok(observations.some(e=>e.stage==='tool_result'&&e.status==='found'))
    assert.ok(observations.some(e=>e.stage==='continuation_sent'))
    assert.ok(!JSON.stringify(observations).includes('PRIVATE_JOURNAL_SENTINEL'))
    assert.ok(!JSON.stringify(observations).includes('hello'))
  }finally{f.stop()}
})

test('one complete response returns each tool result before one continuation; replay never executes twice',async()=>{
  let executions=0;const f=fixture({tools:[tool(async args=>{executions++;return args})]})
  try {
    turn(f);await flush();assert.equal(executions,0,'Replay before setup activation must wait')
    f.activate();await flush()
    assert.equal(executions,1);assert.deepEqual(f.sent.map(e=>e.type),['response.item.create','response.create'])
    assert.equal(f.sent[0].item.call_id,'call_1');assert.deepEqual(JSON.parse(f.sent[0].item.output),{value:'hello'})
    turn(f);await flush();assert.equal(executions,1);assert.equal(f.sent.length,2);assert.equal(f.failed,0)
  }finally{f.stop()}
})

test('multiple function outputs complete before continuation and a later response stays in its delegation',async()=>{
  const f=fixture();f.activate()
  try {
    f.receive(delegation());f.receive(created());f.receive(call());f.receive(call({id:'call_2'}));await flush()
    assert.equal(f.sent.length,0,'Do not continue a response before collecting all its calls')
    f.receive(completed());await flush()
    assert.deepEqual(f.sent.map(e=>e.type),['response.item.create','response.item.create','response.create'])
    f.receive(created('response_2'));f.receive(completed('response_2'));await flush()
    f.receive(delegation());f.receive(call());f.receive(completed());await flush()
    assert.equal(f.sent.length,3);assert.equal(f.failed,0)
  }finally{f.stop()}
})

test('unknown tools and invalid arguments return fixed failures without invoking a tool',async()=>{
  for(const patch of [{name:'not_registered'},{args:'invalid json'},{args:'[]'},{args:'{"value":"x","owner":"other"}'}]) {
    let executions=0;const f=fixture({tools:[tool(async()=>{executions++;return {}})]});f.activate()
    try {
      f.receive(delegation());f.receive(created());f.receive(call(patch));f.receive(completed());await flush()
      assert.equal(executions,0);assert.equal(f.failed,0)
      assert.equal(JSON.parse(f.sent[0].item.output).status,patch.name?'unsupported_tool':'invalid_arguments')
      assert.equal(f.sent[1].type,'response.create')
    }finally{f.stop()}
  }
})

test('tool failures are sanitized and oversized/unserializable outputs fail closed',async()=>{
  for(const execute of [async()=>{throw Error('PRIVATE_SENTINEL')},async()=>({text:'x'.repeat(32769)}),async()=>undefined]) {
    const f=fixture({tools:[tool(execute)]});f.activate()
    try {
      turn(f);await flush()
      assert.ok(!JSON.stringify(f.sent).includes('PRIVATE_SENTINEL'))
      if(f.sent.length)assert.deepEqual(JSON.parse(f.sent[0].item.output),{status:'tool_failed'})
      else assert.equal(f.failed,1)
    }finally{f.stop()}
  }
})

test('authority denial before execution and after a delayed result blocks disclosure',async()=>{
  for(const denyAt of [1,2,3]) {
    let checks=0,executions=0;const f=fixture({authorize:async b=>{assert.deepEqual(b,binding);return ++checks<denyAt},
      tools:[tool(async()=>{executions++;return {private:'not delivered'}})]});f.activate()
    try {
      turn(f);await flush();assert.equal(f.failed,1)
      assert.equal(executions,denyAt===1?0:1)
      assert.equal(f.sent.filter(e=>e.type==='response.create').length,0)
      assert.equal(f.sent.length,denyAt===3?1:0)
    }finally{f.stop()}
  }
})

test('End or disconnect aborts a pending tool and ignores its late result',async()=>{
  const gate=deferred();let signal
  const f=fixture({tools:[tool(async(_,{signal:s})=>{signal=s;return gate.promise})]});f.activate()
  turn(f);await flush();assert.equal(signal.aborted,false)
  f.stop();assert.equal(signal.aborted,true);gate.resolve({private:'late'});await flush()
  assert.deepEqual(f.sent,[]);assert.equal(f.failed,0)
})

test('uncertain result/continuation transport is never retried',async()=>{
  for(const rejectAt of [1,2]) {
    let sends=0,executions=0
    const f=fixture({tools:[tool(async()=>{executions++;return {}})],send:async()=>{if(++sends===rejectAt)throw Error('PRIVATE_SENTINEL')}})
    f.activate();turn(f);await flush();turn(f);await flush()
    assert.equal(f.failed,1);assert.equal(executions,1);assert.equal(sends,rejectAt);f.stop()
  }
})

test('wrong identities, conflicting duplicate calls and provider failure are terminal',async()=>{
  for(const bad of [call({d:'other'}),call({r:'other'}),call({args:'{"value":"changed"}'}),
    envelope({type:'response.failed',response:{id:'response_1'},error:{message:'PRIVATE_SENTINEL'}}),
    envelope({type:'error',message:'PRIVATE_SENTINEL'}),{type:'error',error:{message:'PRIVATE_SENTINEL'}}]) {
    const f=fixture();f.activate();f.receive(delegation());f.receive(created());f.receive(call());f.receive(bad);await flush()
    assert.equal(f.failed,1);assert.equal(f.sent.length,0);f.stop()
  }
})

test('two session bindings cannot borrow each other’s authority or tool state',async()=>{
  const other={...binding,owner:'66666666-6666-4666-8666-666666666666',providerID:'live_other'}
  const seen=[],sent=[]
  const options=backend([tool(async(_,{binding:b})=>{seen.push(b.owner);return {owner:b.owner}})]).attachOptions(other,async b=>b.owner===other.owner)
  const second=createResponsesToolSession({...options.responses,send:async e=>sent.push(e),fail:()=>assert.fail('Other session failed')})
  const first=fixture();first.activate();second.activate()
  try {
    turn(first);turn(second);await flush()
    assert.deepEqual(seen,[other.owner]);assert.equal(JSON.parse(sent[0].item.output).owner,other.owner)
    assert.ok(!JSON.stringify(first.sent).includes(other.owner))
  }finally{first.stop();second.stop()}
})

test('oversized arguments and incomplete function items never execute',async()=>{
  for(const event of [call({args:'x'.repeat(8193)}),envelope({type:'response.output_item.done',
    item:{type:'function_call',call_id:'call_1',name:'synthetic_echo',arguments:'{}',status:'incomplete'}})]) {
    let executions=0;const f=fixture({tools:[tool(async()=>{executions++;return {}})]});f.activate()
    f.receive(delegation());f.receive(created());f.receive(event);await flush()
    assert.equal(f.failed,1);assert.equal(executions,0);assert.deepEqual(f.sent,[]);f.stop()
  }
})

test('missing completion and hung tools time out; response state is bounded',async()=>{
  for(const hung of [false,true]) {
    const f=fixture({timeoutMs:10,tools:[tool(async()=>new Promise(()=>{}))]});f.activate()
    f.receive(delegation());f.receive(created());if(hung){f.receive(call());f.receive(completed())}
    await new Promise(resolve=>setTimeout(resolve,25));assert.equal(f.failed,1);assert.deepEqual(f.sent,[]);f.stop()
  }
  const f=fixture({maxResponses:1});f.receive(delegation());f.receive(delegation('second','response_2'))
  await flush();assert.equal(f.failed,1);f.stop()
})

test('overlapping delegation cancels old suspended work instead of continuing the wrong request',async()=>{
  const gate=deferred();let signal
  const f=fixture({tools:[tool(async(_,{signal:s})=>{signal=s;return gate.promise})]});f.activate()
  turn(f);await flush();f.receive(delegation('new_delegation','new_response'))
  gate.resolve({private:'obsolete'});await flush()
  assert.equal(signal.aborted,true);assert.equal(f.failed,1);assert.deepEqual(f.sent,[]);f.stop()
})

test('accepted continuation send without another response still times out',async()=>{
  const f=fixture({timeoutMs:10});f.activate();turn(f);await flush()
  assert.equal(f.sent.length,2)
  await new Promise(r=>setTimeout(r,25));assert.equal(f.failed,1);f.stop()
})

test('a delegated request without response.created times out without executing or sending',async()=>{
  const f=fixture({timeoutMs:10});f.activate();f.receive(delegation())
  await new Promise(r=>setTimeout(r,25));assert.equal(f.failed,1);assert.deepEqual(f.sent,[]);f.stop()
})

test('invalid Responses binding never opens a socket',async()=>{
  let dials=0
  await assert.rejects(attachSideband(binding.providerID,'synthetic',{responses:{},dial:()=>{dials++;assert.fail('Unexpected dial')}}))
  await assert.rejects(attachSideband('different_session','synthetic',{...backend().attachOptions(binding,async()=>true),dial:()=>{dials++}}))
  assert.equal(dials,0)
})

test('real local sideband socket exchanges tool messages while lifecycle remains metadata-only',async t=>{
  const server=new WebSocketServer({port:0,host:'127.0.0.1'});await once(server,'listening')
  t.after(()=>new Promise(resolve=>server.close(resolve)))
  const connected=once(server,'connection'),gate=deferred();let executions=0
  const options=backend([tool(async()=>{executions++;return gate.promise})]).attachOptions(binding,async()=>true)
  const channel=await attachSideband(binding.providerID,'synthetic',{...options,dial:()=>new WebSocket('ws://127.0.0.1:'+server.address().port)})
  t.after(()=>channel.dispose())
  const [peer]=await connected;const sent=[];peer.on('message',b=>sent.push(JSON.parse(b.toString())))
  const events=[];const drain=(async()=>{for await(const e of channel.events)events.push(e)})()
  channel.activateResponses()
  for(const e of [delegation(),created(),call(),completed(),{type:'session.input_audio.append',audio:'PRIVATE_SENTINEL'},
    {type:'session.input_transcript.delta',delta:'PRIVATE_SENTINEL'},{type:'session.usage.updated',usage:{seconds:2}}])peer.send(JSON.stringify(e))
  for(let i=0;i<50&&executions===0;i++)await new Promise(r=>setTimeout(r,2))
  assert.equal(executions,1)
  for(let i=0;i<50&&events.length===0;i++)await new Promise(r=>setTimeout(r,2))
  assert.deepEqual(events,[{type:'session.usage.updated',sessionID:binding.providerID,seconds:2}])
  gate.resolve({status:'ok'})
  for(let i=0;i<50&&sent.length<2;i++)await new Promise(r=>setTimeout(r,2))
  assert.deepEqual(sent.map(e=>e.type),['response.item.create','response.create'])
  peer.send(JSON.stringify({type:'session.closed',usage:{seconds:3}}))
  for(let i=0;i<50&&events.length<2;i++)await new Promise(r=>setTimeout(r,2))
  assert.deepEqual(events[1],{type:'session.closed',sessionID:binding.providerID,seconds:3})
  channel.dispose();await drain
  assert.ok(!JSON.stringify(events).includes('PRIVATE_SENTINEL'))
})

test('supervisor binds Responses to existing authority and preserves default setup and close protection',async()=>{
  for(const mode of ['ordinary','foundation','pilot']) {
    const enabled=mode!=='ordinary',pilot=mode==='pilot'?{version:1,id:binding.talkID,timeZone:'America/New_York'}:undefined
    let payload,options,activated=0,stopped=0,queue=[],wake,ended=false,state='starting'
    const peer={activateResponses(){activated++},stopResponses(){stopped++},events:{async *[Symbol.asyncIterator](){
      while(!ended){if(queue.length){yield queue.shift();continue}await new Promise(r=>wake=r)}
    }},async closeSession(){queue.push({type:'session.closed',sessionID:binding.providerID,seconds:1});wake?.()},dispose(){ended=true;wake?.()}}
    const rpc=async(name,p)=>{
      if(name==='begin_journal_call')return {user_id:binding.owner,talk_id:binding.talkID,session_id:binding.sessionID,consent_id:binding.consentID,
        claim:binding.claim,setup_claim:binding.claim,voice_reservation:binding.claim,voice_deadline:new Date(Date.now()+60000).toISOString()}
      if(name==='journal_call_state')return {valid:true,state}
      if(name==='update_journal_call'){if(p.p_action==='open')state='open';return true}
      if(name==='record_journal_call_terminal')return true
      assert.fail(name)
    }
    const supervisor=createCallSupervisor({rpc,key:'synthetic',hostGroup:'synthetic',responsesBackend:mode==='foundation'?backend():undefined,
      selectResponsesPilot:responsesPilotSelector(mode==='pilot'?JSON.stringify({owner:binding.owner,sessionID:binding.sessionID,talkID:binding.talkID,timeZone:'America/New_York',expiresAt:new Date(Date.now()+600000).toISOString()}):undefined,{rpc}),
      attach:async(_id,_key,o)=>{options=o;return peer},fetcher:async(_url,init)=>{payload=JSON.parse(init.body);return Response.json({session:{id:binding.providerID},transport:{type:'webrtc',sdp:'v=0\r\nm=audio 9 synthetic\r\n'}},{status:201})}})
    const original={transport:{type:'webrtc',sdp:'offer'},session:{model:'gpt-live-1',store:false,instructions:'Unchanged opening',audio:{output:{voice:'meridian'}},delegation:{type:'client'}}}
    try {
      const answer=await supervisor.setup({grant:{owner:binding.owner,sessionID:binding.sessionID,consentID:binding.consentID},talkID:binding.talkID,payload:original,pilot})
      assert.deepEqual(answer.responsesPilot,pilot?{version:1,id:binding.talkID}:undefined)
      if(pilot)assert.deepEqual(payload.session.delegation.responses.tools.map(t=>t.name),['get_day'])
      if(enabled){assert.deepEqual(options.responses.binding,binding);assert.equal(await options.responses.authorize(),true);state='closing';assert.equal(await options.responses.authorize(),false)}
      else {assert.equal(options,undefined);assert.deepEqual(payload,original)}
      assert.ok(payload.session.instructions.startsWith(original.session.instructions));assert.deepEqual(payload.session.audio,original.session.audio)
      assert.equal(activated,1);await supervisor.closeTalk(binding.owner,binding.talkID);assert.equal(stopped,1)
    }finally{await supervisor.shutdown()}
  }
})

test('private tool verification receives correlated serialized result and cannot alter delivery or fail the call',async()=>{
  let seen
  const f=fixture({verifyTool:value=>{seen=value;value.arguments.value='altered';value.serialized='altered';throw Error('PRIVATE_VERIFY_FAILURE')}})
  try {
    f.activate();turn(f);await flush()
    assert.equal(seen.callID,'call_1');assert.equal(seen.responseID,'response_1');assert.equal(seen.delegationID,'delegation_1')
    assert.deepEqual(JSON.parse(f.sent[0].item.output),{status:'ok',value:'hello'})
    assert.equal(f.failed,0);assert.equal(f.sent[1].type,'response.create')
  }finally{f.stop()}
})


test('private response verification sees the correlated completed answer and failures remain passive',async()=>{
  let seen
  const f=fixture({verifyResponse:value=>{seen=value;throw Error('PRIVATE_VERIFY_FAILURE')}})
  try {
    f.activate();f.receive(delegation());f.receive(created())
    const event=completed();event.event.response.output=[{type:'message',role:'assistant',content:[{type:'output_text',text:'PRIVATE_ANSWER'}]}]
    f.receive(event);await flush()
    assert.equal(seen.responseID,'response_1');assert.equal(seen.delegationID,'delegation_1')
    assert.equal(seen.response.output[0].content[0].text,'PRIVATE_ANSWER')
    assert.equal(f.failed,0);assert.deepEqual(f.sent,[])
  }finally{f.stop()}
})

test('ordinary response ceiling permits 512 objects and retains old replay fingerprints without re-execution',async()=>{
 const observations=[],f=fixture({maxResponses:512,observe:e=>observations.push(e)});f.activate()
 try{
  for(let i=0;i<512;i++){
   f.receive(delegation('d_'+i,'r_'+i));f.receive(created('r_'+i,'d_'+i));f.receive(completed('r_'+i,'d_'+i));await flush()
  }
  f.receive(delegation('d_0','r_0'));f.receive(created('r_0','d_0'));f.receive(completed('r_0','d_0'));await flush()
  assert.equal(f.failed,0);assert.equal(f.sent.length,0)
  f.receive(delegation('d_over','r_over'));await flush();f.receive({type:'session.commentary.appended',client_event_id:f.sent[0].event_id});await flush()
  assert.equal(f.failed,1);assert.equal(f.sent.length,1)
  assert.equal(f.sent[0].type,'session.commentary.append')
  assert.match(f.sent[0].content,/cannot finish/)
  assert.ok(observations.some(e=>e.stage==='backend_limit_reached'&&e.status==='response_limit'))
  f.receive(delegation('another','another'));await flush();assert.equal(f.sent.length,1)
 }finally{f.stop()}
})
test('partial output at token ceiling is reported incomplete, without a read or generation retry',async()=>{
 const observations=[],f=fixture({observe:e=>observations.push(e)});f.activate()
 try{
  f.receive(delegation());f.receive(created())
  f.receive(envelope({type:'response.output_text.delta',response_id:'response_1',delta:'synthetic '.repeat(1500)}))
  f.receive(envelope({type:'response.incomplete',response:{id:'response_1',incomplete_details:{reason:'max_output_tokens'}}}));await flush();f.receive({type:'session.commentary.appended',client_event_id:f.sent[0].event_id});await flush()
  assert.equal(f.failed,1);assert.deepEqual(f.sent.map(e=>e.type),['session.commentary.append'])
  assert.match(f.sent[0].content,/partial reading is incomplete/)
  assert.ok(observations.some(e=>e.status==='output_limit'))
 }finally{f.stop()}
})
test('stale-date new request receives a clock correction without reading, then continues in the same binding',async()=>{
 const {responsesActivation}=await import('./responses-activation.mjs')
 let now=Date.parse('2026-12-06T04:59:59Z'),reads=0
 const chosen=responsesActivation({enabled:true,now:()=>now,rpc:async()=>{reads++;return {status:'not_found'}}})({responses:{version:1,timeZone:'America/New_York'}})
 const options=chosen.backend.attachOptions(binding,async()=>true).responses,sent=[];let f,failed=0
 f=createResponsesToolSession({...options,send:async e=>{
  sent.push(e)
  if(e.type==='session.update'||e.type==='session.instructions.append')setImmediate(()=>f.receive({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id}))
 },fail:()=>failed++})
 f.activate()
 try{
  now+=1000
  f.receive(delegation());f.receive(created());f.receive(call({name:'get_day',args:'{"date":"2026-12-04"}'}));f.receive(completed())
  for(let i=0;i<5;i++)await flush()
  assert.equal(reads,0);assert.equal(failed,0)
  const correction=sent.find(e=>e.item?.type==='function_call_output')
  assert.equal(JSON.parse(correction.item.output).reason,'date_context_updated')
  assert.equal(JSON.parse(correction.item.output).currentLocalDate,'2026-12-06')
  assert.ok(sent.some(e=>e.type==='response.create'));assert.ok(!sent.some(e=>e.type==='session.close'))
  f.receive(created('response_2'));f.receive(call({id:'call_2',name:'get_day',args:'{"date":"2026-12-05"}',r:'response_2'}));f.receive(completed('response_2'))
  for(let i=0;i<3;i++)await flush()
  assert.equal(reads,1);assert.equal(failed,0)
 }finally{f.stop()}
})

// Characterization of an unresolved provider boundary, NOT a passing date-correctness test.
// Managed Responses can finish without a function call while configuration acknowledgements
// are pending. No sideband continuation is needed for that answer to reach Live.
test('no-tool automatic completion has no application barrier during a rollover update',async()=>{
 const {responsesActivation}=await import('./responses-activation.mjs')
 let now=Date.parse('2026-12-06T04:59:59Z'),reads=0,failed=0
 const selected=responsesActivation({enabled:true,now:()=>now,rpc:async()=>{reads++;return {status:'not_found'}}})({responses:{version:1,timeZone:'America/New_York'}})
 const sent=[],observed=[]
 const options=selected.backend.attachOptions(binding,async()=>true).responses
 const f=createResponsesToolSession({...options,observe:e=>observed.push(e),send:async e=>{sent.push(e)},fail:()=>failed++})
 try{
  await f.activate();now+=1000
  f.receive(delegation());f.receive(created());await flush()
  assert.deepEqual(sent.map(e=>e.type),['session.update','session.instructions.append'])
  f.receive(envelope({type:'response.output_item.done',item:{type:'message',role:'assistant',content:[{type:'output_text',text:'Synthetic cached answer'}]}}))
  f.receive(completed());await flush()
  assert.ok(observed.some(e=>e.stage==='response_completed'))
  assert.equal(reads,0);assert.equal(failed,0)
  assert.ok(!sent.some(e=>['response.create','response.item.create','session.close'].includes(e.type)))
  for(const e of [...sent])f.receive({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id})
  await flush()
  assert.equal(sent.length,2,'Acknowledgements do not resample or restart the completed answer')
 }finally{f.stop()}
})

test('startup spanning midnight does not mistake the attach-time clock for configured provider instructions',async()=>{
 const {responsesActivation}=await import('./responses-activation.mjs')
 let now=Date.parse('2026-12-06T04:59:59Z'),reads=0
 const selected=responsesActivation({enabled:true,now:()=>now,rpc:async()=>{reads++;return {status:'not_found'}}})({responses:{version:1,timeZone:'America/New_York'}})
 const configured=selected.configure({session:{instructions:'Opening'}})
 assert.ok(configured.session.delegation.responses.instructions.includes('2026-12-05'))
 now+=1000
 const options=selected.backend.attachOptions(binding,async()=>true).responses,sent=[];let f
 f=createResponsesToolSession({...options,send:async e=>{sent.push(e);if(e.type==='session.update'||e.type==='session.instructions.append')setImmediate(()=>f.receive({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id}))},fail:()=>assert.fail('Clock update closed call')})
 try{
  f.activate();f.receive(delegation());f.receive(created());f.receive(call({name:'get_day',args:'{"date":"2026-12-04"}'}));f.receive(completed())
  for(let i=0;i<5;i++)await flush()
  assert.equal(reads,0);assert.equal(JSON.parse(sent.find(e=>e.item?.type==='function_call_output').item.output).reason,'date_context_updated')
  assert.ok(sent.find(e=>e.type==='session.update').session.delegation.responses.instructions.includes('2026-12-06'))
 }finally{f.stop()}
})

test('End or revoked authority during rollover acknowledgements cannot send a paid continuation',async()=>{
 const {voiceDateContext}=await import('./voice-date-context.mjs')
 for(const mode of ['end','revoked','complete']){
  let now=Date.parse('2026-12-06T04:59:59Z'),allowed=true,reads=0,failed=0
  const date=voiceDateContext('America/New_York',{now:()=>now})
  const b=createLiveResponsesBackend({model:'gpt-6-luna',instructions:'Synthetic rules',dateContext:date,tools:[tool(async()=>{reads++;return {status:'ok'}})]})
  const sent=[];const f=createResponsesToolSession({...b.attachOptions(binding,async()=>allowed).responses,send:async e=>{sent.push(e);if(e.item?.type==='function_call_output')now+=1000},fail:()=>failed++})
  f.activate()
  try{
   turn(f);for(let i=0;i<4;i++)await flush()
   const updates=sent.filter(e=>['session.update','session.instructions.append'].includes(e.type));assert.equal(updates.length,2)
   assert.equal(reads,1) // This request started before midnight: its explicit date remains valid.
   if(mode==='end')f.stop();else if(mode==='revoked')allowed=false
   for(const e of updates)f.receive({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id})
   for(let i=0;i<4;i++)await flush()
   if(mode==='complete'){
    assert.equal(sent.filter(e=>e.type==='response.create').length,1)
    assert.match(sent.find(e=>e.item?.role==='developer').item.content[0].text,/2026-12-05/)
    assert.equal(failed,0)
   }else assert.equal(sent.filter(e=>e.type==='response.create').length,0)
  }finally{f.stop()}
 }
})

test('real sideband routes both clock acknowledgements before releasing startup across midnight',async t=>{
 const {responsesActivation}=await import('./responses-activation.mjs')
 let now=Date.parse('2026-12-06T04:59:59Z')
 const selected=responsesActivation({enabled:true,now:()=>now,rpc:async()=>({status:'not_found'})})({responses:{version:1,timeZone:'America/New_York'}})
 const options=selected.backend.attachOptions(binding,async()=>true)
 const server=new WebSocketServer({port:0,host:'127.0.0.1'});await once(server,'listening')
 const connected=once(server,'connection');now+=1000
 const channel=await attachSideband(binding.providerID,'synthetic',{...options,dial:()=>new WebSocket('ws://127.0.0.1:'+server.address().port)})
 const [peer]=await connected,sent=[]
 peer.on('message',b=>{const e=JSON.parse(b.toString());sent.push(e);if(e.type==='session.update'||e.type==='session.instructions.append')peer.send(JSON.stringify({type:e.type==='session.update'?'session.updated':'session.instructions.appended',client_event_id:e.event_id}))})
 t.after(async()=>{channel.dispose();peer.terminate();await new Promise(r=>server.close(r))})
 assert.equal(await channel.activateResponses(),true)
 assert.deepEqual(sent.map(e=>e.type),['session.update','session.instructions.append'])
 assert.ok(sent[0].session.delegation.responses.instructions.includes('2026-12-06'))
 assert.ok(!sent.some(e=>e.type==='session.close'))
})
test('real sideband routes the fixed exhaustion acknowledgement without retaining commentary in lifecycle events',async t=>{
 const observations=[]
 const options=createLiveResponsesBackend({model:'gpt-6-luna',instructions:'Synthetic',observe:e=>observations.push(e)}).attachOptions(binding,async()=>true)
 const server=new WebSocketServer({port:0,host:'127.0.0.1'});await once(server,'listening')
 const connected=once(server,'connection')
 const channel=await attachSideband(binding.providerID,'synthetic',{...options,dial:()=>new WebSocket('ws://127.0.0.1:'+server.address().port)})
 const [peer]=await connected;let id
 peer.on('message',b=>{const e=JSON.parse(b.toString());if(e.type==='session.commentary.append'){id=e.event_id;peer.send(JSON.stringify({type:'session.commentary.appended',client_event_id:id}))}})
 t.after(async()=>{channel.dispose();peer.terminate();await new Promise(r=>server.close(r))})
 const closed=once(peer,'close');channel.activateResponses()
 for(const e of [delegation(),created(),envelope({type:'response.incomplete',response:{id:'response_1',incomplete_details:{reason:'max_output_tokens'}}})])peer.send(JSON.stringify(e))
 await closed
 assert.match(id,/^journal_backend_limit_output_/)
 assert.ok(observations.some(e=>e.stage==='backend_limit_notice_accepted'))
 const events=[];for await(const e of channel.events)events.push(e)
 assert.deepEqual(events,[])
})
