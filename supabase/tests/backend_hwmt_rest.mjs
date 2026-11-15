// Local disposable PostgREST only; environment values are synthetic test credentials.
import assert from 'node:assert/strict';import {runOne,prepare,commit} from '../functions/hwmt-runner/core.mjs';
import fs from 'node:fs/promises';import {execFileSync} from 'node:child_process';
const url=process.env.HWMT_TEST_REST;if(!url?.startsWith('http://127.0.0.1:'))throw Error('Local REST required');
assert(process.env.HWMT_TEST_PGSOCKET?.startsWith('/tmp/hwmt-'));
const headers={'Content-Type':'application/json',Authorization:`Bearer ${process.env.HWMT_TEST_JWT}`};
const rpc=async(name,p)=>{if(name==='claim_hwmt_backend')p={...p,p_now:'2026-11-10T03:01:00Z'};const r=await fetch(`${url}/rpc/${name}`,{method:'POST',headers,body:JSON.stringify(p)});if(!r.ok)throw Error(`RPC ${name}: ${r.status} ${await r.text()}`);return r.json();};
const real=process.env.HWMT_TEST_REAL_OPENAI==='1';
let calls=0;const respond=async body=>{calls++;
 if(real){
  if(!process.env.OPENAI_API_KEY)throw Error('Explicit real-model test requires key');
  const r=await fetch('https://api.openai.com/v1/responses',{method:'POST',headers:{Authorization:`Bearer ${process.env.OPENAI_API_KEY}`,'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(45000)});
  if(!r.ok)throw Error(`Provider status ${r.status}`);const e=await r.json();if(e.status!=='completed')throw Error('Provider incomplete');
  if(process.env.HWMT_TEST_USAGE_FILE)await fs.writeFile(process.env.HWMT_TEST_USAGE_FILE,JSON.stringify({model:e.model,usage:e.usage,status:e.status}));
  const output=(e.output??[]).flatMap(x=>x.content??[]).find(x=>x.type==='output_text');if(!output)throw Error('Missing output');return JSON.parse(output.text);
 }
 const x=JSON.parse(body.input).dialogue.find(x=>x.speaker==='user');return {findings:[{pillar:'health',text:'The user reported a walk.',evidence:[{sourceID:x.sourceID,quote:x.text}],replaces:[]}]};};
execFileSync(process.env.HWMT_TEST_PSQL,['-h',process.env.HWMT_TEST_PGSOCKET,'-p','55483','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-c',`update public.hwmt_backend_settings set first_day='2026-11-08';
insert into public.journal_entries(user_id,record_key,day_key,payload) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-08','2026-11-08','{"journal":"Synthetic empty day"}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','cccccccc-cccc-4ccc-8ccc-cccccccccccc','2026-11-08','CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC','{"schemaVersion":4,"conversationID":"CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC","revision":1,"dayKey":"2026-11-08","startedAt":814900000,"endedAt":814900010,"state":"ended","transcript":"Assistant: Hello."}',1);`],{stdio:'pipe'});
assert.equal((await runOne({rpc,respond})).state,'held');assert.equal(calls,0);
const emptyJob=await fetch(`${url}/hwmt_backend_jobs?day_key=eq.2026-11-08`,{headers});
assert.equal((await emptyJob.json())[0].error_code,'no_user_speech');
assert.equal((await runOne({rpc,respond})).state,'complete');assert.equal(calls,1);
assert.equal((await runOne({rpc,respond})).state,'idle');assert.equal(calls,1);
const r=await fetch(`${url}/daily_findings?day_key=eq.2026-11-09`,{headers});assert.equal(r.status,200);const rows=await r.json();assert.equal(rows.length,1);assert.equal(rows[0].payload.hwmt.batches.length,1);if(!real)assert.equal(rows[0].payload.health,'The user reported a walk.');
if(process.env.HWMT_TEST_FIXTURE)await fs.writeFile(process.env.HWMT_TEST_FIXTURE,JSON.stringify(rows[0].payload));
console.log('PASS: real local service JWT/PostgREST claim → synthetic model → validated atomic finding save → idempotent replay/readback');

if(!real){
 const admin=sql=>execFileSync(process.env.HWMT_TEST_PSQL,['-h',process.env.HWMT_TEST_PGSOCKET,'-p','55483','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-c',sql],{stdio:'pipe'});
 admin(`update public.hwmt_backend_settings set first_day='2026-11-07';
 insert into public.journal_entries(user_id,record_key,day_key,payload) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-07','2026-11-07','{"journal":"Synthetic recovery day"}');
 insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','dddddddd-dddd-4ddd-8ddd-dddddddddddd','2026-11-07','DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD','{"schemaVersion":4,"conversationID":"DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD","revision":1,"dayKey":"2026-11-07","startedAt":814800000,"endedAt":814800010,"state":"interrupted","transcript":"User: I walked."}',1);`);
 assert.equal((await runOne({rpc,respond})).state,'idle');assert.equal(calls,1);
 admin(`update public.session_conversations set revision=2,payload=jsonb_set(jsonb_set(payload,'{revision}','2'),'{transcript}','"User: I walked. Then I rested."') where day_key='2026-11-07';`);
 assert.equal((await runOne({rpc,respond})).state,'idle');assert.equal(calls,1);
 admin(`insert into public.session_contributions(user_id,record_key,day_key,conversation_key,source_revision,payload) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD','2026-11-07','DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD',2,'{"conversationID":"DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD","dayKey":"2026-11-07","createdAt":814800010,"sections":"","userWords":"","sourceRevision":2}');`);
 assert.equal((await runOne({rpc,respond})).state,'complete');assert.equal(calls,2);
 assert.equal((await runOne({rpc,respond})).state,'idle');assert.equal(calls,2);
 const recovered=await fetch(`${url}/daily_findings?day_key=eq.2026-11-07`,{headers});
 const batch=(await recovered.json())[0].payload.hwmt.batches[0];
 assert(batch.sourceRanges.every(x=>x.revision===2));
 console.log('PASS: interrupted initial/recovered checkpoints wait; exact organization receipt releases final revision once');
}

const rawResponse=await fetch(`${url}/session_conversations`,{headers});const raw=(await rawResponse.json()).find(x=>x.day_key==='2026-11-09');
const changed=await fetch(`${url}/session_conversations?record_key=eq.${raw.record_key}`,{method:'PATCH',headers,body:JSON.stringify({revision:2,payload:{...raw.payload,revision:2,transcript:'User: I corrected my earlier report.'}})});assert.equal(changed.status,403,'Worker must not be able to rewrite raw transcripts');
execFileSync(process.env.HWMT_TEST_PSQL,['-h',process.env.HWMT_TEST_PGSOCKET,'-p','55483','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-c',"update public.session_conversations set revision=2,payload=jsonb_set(payload,'{revision}','2') where day_key='2026-11-09'"],{stdio:'pipe'});
assert.equal(await rpc('claim_hwmt_backend',{}),null);
const held=await fetch(`${url}/daily_findings?day_key=eq.2026-11-09`,{headers});const retained=(await held.json())[0];
assert.equal(retained.payload.hwmt.reviewRequired,true);assert.equal(retained.payload.health,rows[0].payload.health);
console.log('PASS: post-completion source correction flags review while preserving earlier findings');
