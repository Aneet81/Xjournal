import test from 'node:test';import assert from 'node:assert/strict';
import {prepare,commit,runOne,runTick,Held} from '../functions/hwmt-runner/core.mjs';
const make=(text='User: I walked today.\nAssistant: How did it feel?\nUser: I felt calm.')=>({job:{deletion_generation:0,id:'a'.repeat(64),user_id:'77777777-7777-4777-8777-777777777777',day_key:'2026-11-26',lease:'first',finding_revision:0},settings:{word_threshold:1200,ai_consent_version:1,ai_consent_at:'2026-11-01T00:00:00Z',ai_consent_id:'77777777-7777-4777-8777-777777777777'},due:true,sessions:[{revision:1,payload:{schemaVersion:4,conversationID:'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',dayKey:'2026-11-26',revision:1,state:'ended',startedAt:1,transcript:text}}],finding:null});
const limits={maxBytes:12000,pieceBytes:2048};
function answer(p) {return p.excerpts.some(x=>x.source.speaker==='user')?{findings:[{pillar:'health',text:'A synthetic report.',evidence:[{sourceIndex:0}],replaces:[]}]}:{findings:[]};}

test('251 and 1100 user turns use numeric references and one unchanged input',async()=>{
 for(const n of [251,1100]) {
  const text=Array.from({length:n},()=>['User: I walked home.','Assistant: Okay.'].join('\n')).join('\n');const p=await prepare(make(text));
  assert.equal(p.totalParts,1);assert.equal(JSON.parse(p.body.input).sources[0].text,text);
  const schema=p.body.text.format.schema.properties.findings.items.properties.evidence.items.properties;
  assert.deepEqual(schema,{sourceIndex:{type:'integer',minimum:0,maximum:n-1}});
  assert(!JSON.stringify(p.body.text.format.schema).includes('backend-script'));
 }
});

test('Unicode, repeated words, speaker labels and recovery bytes partition exactly',async()=>{
 const c=make('User: '+('I said yes yes. 🌳 café e\u0301 नमस्ते\n'.repeat(600))+'\nAssistant: '+('I hear you.\n'.repeat(400))+'\nUser: '+('I rested. '.repeat(1000)));
 c.typedJournal=[{id:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',text:'  Original typed text.\n'.repeat(900),createdAt:2}];
 const p=await prepare(c,limits);assert(p.totalParts>2);
 for(const original of p.originals) {
  const key=original.sessionID??original.sourceID;
  const pieces=p.pages.flatMap(x=>x.sources).filter(s=>s.originalKey===key);
  assert.equal(pieces.map(x=>x.text).join(''),original.text);
  let cursor=0;for(const s of pieces){assert.equal(s.startUTF8,cursor);cursor=s.endUTF8;assert.equal(Buffer.byteLength(s.text),s.endUTF8-s.startUTF8);}
  assert.equal(cursor,Buffer.byteLength(original.text));
 }
 assert.equal(p.pages.reduce((n,x)=>n+x.words,0),p.words);
 assert.equal(JSON.parse(p.body.input).window.contextComplete,false);
});

test('durable continuation restarts safely and final batch retains every piece',async()=>{
 const c=make('User: '+('I walked. 🌳 I walked.\n'.repeat(1200)));let current=structuredClone(c),finished=null,calls=0,checkpoints=0;
 const first=await prepare(c,limits);const snapshots=[];
 const rpc=async(name,args)=>{
  if(name==='claim_hwmt_backend')return structuredClone(current);
  if(name==='checkpoint_hwmt_backend'){
   assert.equal(args.p_expected_part,current.job.progress?.nextPart??0);
   current.job.progress=JSON.parse(JSON.stringify(args.p_progress));snapshots.push(structuredClone(args.p_progress));checkpoints++;return true;
  }
  if(name==='finish_hwmt_backend'){if(args.p_state==='complete')finished=args.p_payload;return true;}
  return true;
 };
 for(let i=0;i<first.totalParts;i++) {
  // Rebuild everything from JSON as on another worker process; no in-memory continuation assumptions.
  current=JSON.parse(JSON.stringify(current));
  const result=await runOne({rpc,limits,respond:async()=>{calls++;return answer(await prepare(current,limits));}});
  assert.equal(result.state,i===first.totalParts-1?'complete':'continuing');
  if(i<first.totalParts-1)assert.equal(finished,null,'Partial output is not published');
 }
 assert.equal(calls,first.totalParts);assert.equal(checkpoints,first.totalParts-1);
 const batches=finished.hwmt.batches;assert.equal(batches.length,first.totalParts);
 assert.equal(new Set(batches.map(x=>x.id)).size,batches.length);assert.equal(batches.at(-1).id,c.job.id);
 assert(batches.every(x=>x.id.length===64&&!x.contextComplete&&x.chainID===c.job.id));
 assert.equal(batches.reduce((n,b)=>n+b.userWords,0),first.words);
 assert.equal(batches.flatMap(b=>b.sourceRanges).reduce((n,r)=>n+r.endUTF8-r.startUTF8,0),Buffer.byteLength(c.sessions[0].payload.transcript)-6);
 for(let i=1;i<batches.length;i++)assert.deepEqual(batches[i].previousBatchIDs,batches.slice(0,i).map(b=>b.id));
 const originalBody=JSON.parse((await prepare(c,limits)).body.input);assert.equal(snapshots[0].payload.hwmt.batches.length,1);
 assert(originalBody.sources[0].text.startsWith('User: '));
});

test('provider failure repeats only current unsaved piece; lost checkpoint ack advances once',async()=>{
 const c=make('User: '+'Original sentence. '.repeat(2500));let modelCalls=0,failProvider=false,loseAck=true,completed;
 const rpc=async(n,a)=>{
  if(n==='claim_hwmt_backend')return structuredClone(c);
  if(n==='checkpoint_hwmt_backend'){c.job.progress=structuredClone(a.p_progress);if(loseAck){loseAck=false;throw Error('lost acknowledgment');}return true;}
  if(n==='finish_hwmt_backend'){if(a.p_state==='complete')completed=a.p_payload;return true;}
  return true;
 };
 assert.equal((await runOne({rpc,limits,respond:async()=>{modelCalls++;return {findings:[]};}})).state,'failed');
 assert.equal(c.job.progress.nextPart,1);const stable=structuredClone(c.job.progress);
 failProvider=true;
 assert.equal((await runOne({rpc,limits,respond:async()=>{modelCalls++;throw Error('offline');}})).state,'failed');
 assert.deepEqual(c.job.progress,stable);
 assert.equal((await runOne({rpc,limits,respond:async()=>{modelCalls++;return {findings:[]};}})).state,'continuing');
 assert.equal(c.job.progress.nextPart,2);assert.equal(c.job.progress.payload.hwmt.batches.length,2);
 assert.equal(completed,undefined);assert.equal(modelCalls,3);
});

test('changed source or prompt plan rejects continuation without consuming it',async()=>{
 const c=make('User: '+'Original 🌳 text. '.repeat(2000));const p=await prepare(c,limits),payload=commit(c,p,{findings:[]});
 c.job.progress={version:1,planHash:p.planHash,nextPart:1,totalParts:p.totalParts,payload};
 const before=JSON.stringify(c.job.progress);c.sessions[0].payload.transcript+='A changed word.';
 await assert.rejects(()=>prepare(c,limits),/continuation_changed/);assert.equal(JSON.stringify(c.job.progress),before);
});

test('partial output preserves earlier accepted daily batches and user evidence only',async()=>{
 const c=make();const initial=await prepare(c);const old=commit(c,initial,answer(initial));
 c.finding=old;c.job.id='b'.repeat(64);c.job.finding_revision=1;
 c.sessions[0].payload.transcript='Assistant: '+'Context only. '.repeat(2200)+'\nUser: '+'My new report. '.repeat(1200);
 const p=await prepare(c,limits);assert(p.totalParts>1);
 assert(p.excerpts.every(x=>x.source.speaker==='assistant'));
 assert.throws(()=>commit(c,p,{findings:[{pillar:'health',text:'No user proof.',evidence:[{sourceIndex:0}],replaces:[]}]}),/unknown_source/);
 const payload=commit(c,p,{findings:[]});assert.deepEqual(payload.hwmt.batches[0],old.hwmt.batches[0]);
});

test('bounded tick handles waiting and due users independently; errors do not cancel others',async()=>{
 const a=make();a.due=false;const b=make();b.job.user_id='88888888-8888-4888-8888-888888888888';b.job.id='b'.repeat(64);
 const jobs=[a,b,null];let sent=0;
 const result=await runTick({rpc:async(n)=>n==='claim_hwmt_backend'?jobs.shift():true,respond:async()=>{sent++;return {findings:[]};}},{concurrency:3});
 assert.equal(sent,1);assert.deepEqual(result.counts,{waiting:1,complete:1,idle:1});
 let claims=0;
 const mixed=await runTick({rpc:async(n)=>{if(n==='claim_hwmt_backend'){if(claims++===0)throw Error('temporary transport');return null;}return true;},respond:async()=>assert.fail('No work')},{concurrency:2});
 assert.deepEqual(mixed.counts,{worker_unavailable:1,idle:1});
});

test('excessive source capacity is explicitly held with original text intact and no AI call',async()=>{
 const text='User: '+'x'.repeat(8*1024*1024+1);const c=make(text);let calls=0,error;
 const result=await runOne({rpc:async(n,a)=>n==='claim_hwmt_backend'?c:(error=a?.p_error,true),respond:async()=>{calls++;return {findings:[]};}});
 assert.equal(result.state,'held');assert.equal(error,'capacity_requires_review');assert.equal(calls,0);
 assert.equal(c.sessions[0].payload.transcript,text);
});

test('confirmed recovery and whitespace-only windows keep exact bytes and cannot invent evidence',async()=>{
 const c=make();const live='Assistant: '+'Context. '.repeat(1400)+'\nUser: '+('User yes yes. 🌳 '.repeat(900));
 const recovered='Recovered original words. café '.repeat(900);
 c.sessions[0].payload.transcript=live+'\n'+recovered;
 c.sessions[0].payload.recoveryStartUTF8=Buffer.byteLength(live+'\n');c.sessions[0].payload.state='interrupted';
 const p=await prepare(c,limits);
 assert.equal(p.pages.flatMap(x=>x.sources).map(s=>s.text).join(''),c.sessions[0].payload.transcript);
 const recoveredRanges=p.pages.flatMap(x=>x.excerpts).filter(x=>x.source.origin==='confirmed_recovered_audio');
 assert.equal(recoveredRanges.map(x=>x.text).join(''),recovered);
 assert.equal(p.pages.reduce((n,x)=>n+x.words,0),p.words);
 const blank=make('User: '+' '.repeat(10000)+'\nUser: I walked.');
 const b=await prepare(blank,limits);assert(b.totalParts>1);
 assert.throws(()=>commit(blank,b,{findings:[{pillar:'health',text:'Unsupported.',evidence:[{sourceIndex:0}],replaces:[]}]}),/unknown_source/);
 assert.deepEqual(commit(blank,b,{findings:[]}).hwmt.batches[0].findings,[]);
});
