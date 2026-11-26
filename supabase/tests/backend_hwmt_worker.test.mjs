import test from 'node:test';import assert from 'node:assert/strict';
import {prepare,commit,runOne,runTick,Held} from '../functions/hwmt-runner/core.mjs';
const make=(due=true)=>({job:{deletion_generation:0,id:'a'.repeat(64),user_id:'77777777-7777-4777-8777-777777777777',day_key:'2026-11-08',lease:'lease'},settings:{word_threshold:1200,ai_consent_version:1,ai_consent_at:'2026-11-01T00:00:00Z',ai_consent_id:'77777777-7777-4777-8777-777777777777'},due,sessions:[{key:'session',revision:4,payload:{schemaVersion:4,conversationID:'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',dayKey:'2026-11-08',revision:4,state:'ended',startedAt:10,transcript:'User: I walked in the park.\nAssistant: Did that help?\nUser: Yes, I felt calm.'}}],finding:null});
test('threshold waits; selected time processes short full dialogue',async()=>{const c=make(false),p=await prepare(c);assert.equal(p.eligible,false);assert(p.body.input.includes('Did that help?'));c.due=true;assert.equal((await prepare(c)).eligible,true);});
test('1200 user words after End; assistant does not count',async()=>{let c=make(false);c.sessions[0].payload.transcript='User: '+ 'word '.repeat(1199)+'\nAssistant: '+'more '.repeat(2000);assert.equal((await prepare(c)).eligible,false);c.sessions[0].payload.transcript+='\nUser: final';assert.equal((await prepare(c)).eligible,true);c.sessions[0].payload.state='capturing';await assert.rejects(()=>prepare(c),Held);});
test('exact user evidence only; empty findings valid; repetition stays',async()=>{const c=make(),p=await prepare(c);const user=p.excerpts[0];const a={findings:[{pillar:'health',text:'A walk helped.',evidence:[{sourceID:user.sourceID,quote:'I walked in the park.'}],replaces:[]}]};assert.equal(commit(c,p,a).hwmt.batches.length,1);const p2=await prepare(c);assert.equal(commit(c,p2,{findings:[]}).health,'');const bad=structuredClone(a);bad.findings[0].evidence[0]={sourceID:p.excerpts[1].sourceID,quote:'Did that help?'};assert.throws(()=>commit(c,p,bad),Held);});
test('UTF8 recovery is distinct user evidence with full dialogue retained',async()=>{const c=make();const p=c.sessions[0].payload;p.transcript='Assistant: Hello 🌳\nI feel tired.';p.recoveryStartUTF8=new TextEncoder().encode('Assistant: Hello 🌳\n').length;p.state='interrupted';const job=await prepare(c);assert.equal(job.excerpts[1].text,'I feel tired.');assert.equal(job.excerpts[1].source.origin,'confirmed_recovered_audio');});
test('oversized input becomes exact linked pieces instead of dropping text',async()=>{
 const c=make();c.sessions[0].payload.transcript='User: '+'x'.repeat(400000);const p=await prepare(c);
 assert(p.totalParts>1);assert.equal(p.pages.flatMap(x=>x.sources).map(x=>x.text).join(''),c.sessions[0].payload.transcript);
 assert(Buffer.byteLength(JSON.stringify(p.body))<=380000);
});
test('waiting never calls provider; failure retained; stale finish not called complete',async()=>{const calls=[];const rpc=async(name,p)=>{calls.push([name,p]);return name==='claim_hwmt_backend'?make(false):true;};let sent=0;assert.equal((await runOne({rpc,respond:async()=>{sent++;}})).state,'waiting');assert.equal(sent,0);const rpc2=async(n,p)=>n==='claim_hwmt_backend'?make(): (calls.push([n,p]),true);assert.equal((await runOne({rpc:rpc2,respond:async()=>{throw Error('transport');}})).state,'failed');assert.equal(calls.at(-1)[1].p_error,'provider_or_transport');});
test('source order and exact repetitions preserved; stale completion reported held',async()=>{const c=make();c.sessions[0].payload.transcript='User: I went home.\nAssistant: And then?\nUser: I went home.';const p=await prepare(c);assert.equal(p.excerpts.filter(x=>x.text==='I went home.').length,2);let completed=0;const rpc=async(name,args)=>name==='claim_hwmt_backend'?c:name==='hwmt_ai_sharing_allowed'||name==='hwmt_deletion_job_current'?true:(completed++,false);assert.equal((await runOne({rpc,respond:async()=>({findings:[]})})).state,'held');assert.equal(completed,1);});

test('native owner casing is retained across backend append',async()=>{const c=make();c.job.user_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';c.finding={health:'',wealth:'',mood:'',time:'',hwmt:{version:1,owner:'account:AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',epoch:0,displayEpoch:0,enrolledSessions:[],legacy:{health:'',wealth:'',mood:'',time:''},batches:[],heldJobs:[],reviewRequired:false}};const p=await prepare(c);assert.equal(commit(c,p,{findings:[]}).hwmt.owner,c.finding.hwmt.owner);});

test('empty and assistant-only jobs stop waiting without a provider call',async()=>{
 for(const transcript of ['', 'Assistant: How was your day?']){
  const c=make();c.sessions[0].payload.transcript=transcript;let pending=true,calls=0,finished;
  const rpc=async(n,p)=>n==='claim_hwmt_backend'?(pending?c:null):(pending=false,finished=p,true);
  assert.equal((await runOne({rpc,respond:async()=>{calls++;}})).state,'held');
  assert.equal(finished.p_error,'no_user_speech');assert.equal(calls,0);
  assert.equal((await runOne({rpc,respond:async()=>{calls++;}})).state,'idle');
 }
});

test('missing, stale or withdrawn server permission never dispatches',async()=>{
 for(const version of [undefined,0,1]){
  const c=make();c.settings.ai_consent_version=version;let sent=0;
  const rpc=async n=>n==='claim_hwmt_backend'?c:n==='hwmt_ai_sharing_allowed'?false:true;
  assert.equal((await runOne({rpc,respond:async()=>{sent++;return {findings:[]};}})).state,'permission_required');assert.equal(sent,0);
 }
});
test('revoked after provider dispatch withholds result without completing job',async()=>{
 const c=make();let checks=0,sent=0;const finishes=[];
 const rpc=async(n,p)=>n==='claim_hwmt_backend'?c:n==='hwmt_ai_sharing_allowed'?(++checks===1):n==='hwmt_deletion_job_current'?true:(finishes.push(p),true);
 assert.equal((await runOne({rpc,respond:async()=>{sent++;return {findings:[]};}})).state,'permission_required');
 assert.equal(sent,1);assert.equal(finishes.length,1);assert.equal(finishes[0].p_state,'waiting');
});
test('permission lookup outage fails closed without provider dispatch',async()=>{
 let sent=0;const rpc=async n=>{if(n==='claim_hwmt_backend')return make();if(n==='hwmt_ai_sharing_allowed')throw Error('offline');return true;};
 assert.equal((await runOne({rpc,respond:async()=>{sent++;}})).state,'failed');assert.equal(sent,0);
});


test('full owner guide and unchanged sources travel together in one provider call on every run', async()=>{
 const {HWMT_SYSTEM_PROMPT}=await import('../functions/hwmt-runner/prompt.mjs');
 for(const mode of ['talk','typed','mixed']) {
  const c=make(); const original='User: I worked late.  I worked late.\nAssistant: Did you eat?\nUser: I ordered dinner — ₹50.\n';
  c.sessions[0].payload.transcript=original;
  c.typedJournal=mode==='talk'?[]:[{id:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',text:'  I felt worried.\nThen I rested.  ',createdAt:12}];
  if(mode==='typed')c.sessions=[];
  let sent=0; const rpc=async n=>n==='claim_hwmt_backend'?c:true;
  const result=await runOne({rpc,respond:async body=>{
   sent++;assert.equal(body.instructions,HWMT_SYSTEM_PROMPT+'\n\n'+(await import('../functions/hwmt-runner/prompt.mjs')).HWMT_RESPONSE_RULES);
   const input=JSON.parse(body.input);
   if(mode!=='typed')assert.equal(input.sources.find(s=>s.kind==='talk').text,original);
   if(mode!=='talk')assert.equal(input.sources.find(s=>s.kind==='typed_journal').text,c.typedJournal[0].text);
   assert.equal(body.previous_response_id,undefined);return {findings:[]};
  }});
  assert.equal(sent,1);assert.equal(result.state,'complete');
 }
});

test('typed threshold, mixed accumulation, invalid typed IDs and one Connection paragraph', async()=>{
 const c=make(false);c.sessions=[];c.typedJournal=[{id:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',text:'word '.repeat(1199),createdAt:12}];
 assert.equal((await prepare(c)).eligible,false);
 c.typedJournal[0].text+='last';const p=await prepare(c);assert.equal(p.words,1200);assert.equal(p.eligible,true);
 const x=p.excerpts[0];const item={pillar:'connection',text:'The reported late work affected rest and mood.',evidence:[{sourceID:x.sourceID,quote:'word'}],replaces:[]};
 const saved=commit(c,p,{findings:[item]});assert.equal(saved.connection,item.text);
 assert.equal(saved.hwmt.batches[0].sourceRanges[0].origin,'typed_journal');
 assert.throws(()=>commit(c,p,{findings:[item,item]}),Held);
 assert.equal(p.state.batches.length,0,'commit does not mutate a prepared retry source');
 const invalid=structuredClone(c);invalid.typedJournal.push({...invalid.typedJournal[0]});await assert.rejects(()=>prepare(invalid),Held);
 const mixed=make(false);mixed.sessions[0].payload.transcript='User: '+ 'spoken '.repeat(600);mixed.typedJournal=[{id:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',text:'typed '.repeat(600),createdAt:12}];
 assert.equal((await prepare(mixed)).words,1200);assert.equal((await prepare(mixed)).eligible,true);
});

test('evidence failures identify rule and section without storing source words',async()=>{
 const c=make(),p=await prepare(c);
 for(const [sourceID,quote,reason] of [
  ['unknown','I walked','unknown_source'],
  [p.excerpts[1].sourceID,'Did that help?','assistant_source'],
  [p.excerpts[0].sourceID,'','missing_quote'],
  [p.excerpts[0].sourceID,'I never said this.','quote_mismatch']]) {
  assert.throws(()=>commit(c,p,{findings:[{pillar:'health',text:'Synthetic.',evidence:[{sourceID,quote}],replaces:[]}]}),{message:'invalid_evidence_health_'+reason});
  assert.equal(p.state.batches.length,0);
 }
});

test('strict model schema uses bounded user indexes without an enum ceiling',async()=>{
 const p=await prepare(make());
 const allowed=p.body.text.format.schema.properties.findings.items.properties.evidence.items.properties.sourceIndex;
 assert.deepEqual(allowed,{type:'integer',minimum:0,maximum:1});
 const item={pillar:'health',text:'A walk.',evidence:[{sourceIndex:0}],replaces:[]};
 assert.equal(commit(make(),p,{findings:[item]}).hwmt.batches[0].findings[0].evidence[0].sourceID,p.excerpts[0].sourceID);
 for(const index of [-1,2,1.5,10000])assert.throws(()=>commit(make(),p,{findings:[{...item,evidence:[{sourceIndex:index}]}]}),/unknown_source/);
});
test('model selects user passages and server copies exact evidence without another call',async()=>{
 const c=make();c.sessions[0].payload.transcript='User: I walked.  I walked.\nI felt calm — really calm.\nAssistant: Good.';
 const p=await prepare(c);const user=p.excerpts[0];
 const schema=p.body.text.format.schema.properties.findings.items.properties.evidence.items;
 assert.deepEqual(schema.required,['sourceIndex']);assert.equal(schema.properties.quote,undefined);
 const answer={findings:[{pillar:'mood',text:'The user reported feeling calm.',evidence:[{sourceID:user.sourceID}],replaces:[]}]};
 const one=commit(c,p,answer);const two=commit(c,p,answer);
 assert.equal(one.hwmt.batches[0].findings[0].evidence[0].quote,user.text);
 assert.equal(two.hwmt.batches.length,1);assert.equal(p.state.batches.length,0);
 assert.throws(()=>commit(c,p,{findings:[{...answer.findings[0],evidence:[{sourceID:p.excerpts[1].sourceID}]}]}),/assistant_source/);
});

test('one provider call saves selected original evidence through normal worker path',async()=>{
 const c=make(),p=await prepare(c);let calls=0,saved;
 const result=await runOne({rpc:async(name,args)=>{
  if(name==='claim_hwmt_backend')return c;
  if(name==='finish_hwmt_backend')saved=args;
  return true;
 },respond:async()=>{calls++;return {findings:[{pillar:'health',text:'A walk was reported.',evidence:[{sourceID:p.excerpts[0].sourceID}],replaces:[]}]};}});
 assert.equal(calls,1);assert.equal(result.state,'complete');
 assert.equal(saved.p_payload.hwmt.batches[0].findings[0].evidence[0].quote,p.excerpts[0].text);
});
