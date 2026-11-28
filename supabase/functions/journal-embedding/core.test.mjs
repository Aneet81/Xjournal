import test from 'node:test';
import assert from 'node:assert/strict';
import {MODEL, DIMENSIONS, parseEmbeddings, runTick, createHandler, safeCode} from './core.mjs';
const vector = () => Array(DIMENSIONS).fill(0.01);
const job = {user_id:'owner', day_key:'2000-01-01', lease:'lease', chunks:[{part:0,content:'Journal: Synthetic.'},{part:1,content:'Learned: Synthetic.'}]};
const envelope = () => ({model:MODEL,data:job.chunks.map((_,index) => ({index,embedding:vector()}))});
test('maps out of order provider indexes back to exact source parts', () => {
  const response=envelope();response.data.reverse();
  assert.deepEqual(parseEmbeddings(response,job.chunks).map(x=>x.part),[0,1]);
});
test('rejects partial, duplicate, invalid dimension, nonfinite and wrong model responses', () => {
  for (const mutate of [x=>x.data.pop(),x=>x.data[1].index=0,x=>x.data[0].embedding.pop(),
    x=>x.data[0].embedding[0]=Infinity,x=>x.model='other',x=>x.data[0].embedding[0]='0.1']) {
    const response=envelope();mutate(response);assert.throws(()=>parseEmbeddings(response,job.chunks),/provider_output/);
  }
});
test('tick reconciles, admits, embeds float output and checkpoints without caller source',async()=>{
  const calls=[];let claimed=false;
  const rpc=async(name,params)=>{calls.push(name);if(name==='claim_journal_embedding'){if(claimed)return null;claimed=true;return job;}return true;};
  const result=await runTick({rpc,embed:async body=>{assert.equal(body.encoding_format,'float');assert.equal(body.dimensions,1536);assert.deepEqual(body.input,job.chunks.map(x=>x.content));return envelope();}});
  assert.equal(result.batches,1);assert.deepEqual(calls,['reconcile_journal_embeddings','claim_journal_embedding','journal_embedding_current','finish_journal_embedding','claim_journal_embedding']);
});
test('revoked/stale work never reaches provider',async()=>{
  let n=0;let provider=0;
  await runTick({rpc:async name=>name==='claim_journal_embedding'?(n++===0?job:null):name==='journal_embedding_current'?false:true,
    embed:async()=>{provider++;return envelope();}});assert.equal(provider,0);
});
test('provider failure records only safe retry code',async()=>{
  let n=0;let saved;
  await runTick({rpc:async(name,p)=>name==='claim_journal_embedding'?(n++===0?job:null):name==='fail_journal_embedding'?(saved=p):true,
    embed:async()=>{throw Error('private provider content');}});
  assert.equal(saved.p_code,'worker_failure');assert.equal(safeCode(Error('provider_rate_limit')),'provider_rate_limit');
});
test('late publication rejection is not counted as success',async()=>{
  let n=0;const result=await runTick({rpc:async name=>name==='claim_journal_embedding'?(n++===0?job:null):name==='finish_journal_embedding'?false:true,embed:async()=>envelope()});
  assert.equal(result.batches,0);
});
test('only private scheduler POST is admitted and missing config never calls provider',async()=>{
  let requests=0;const handler=createHandler({env:n=>n==='HWMT_RUNNER_SECRET'?'synthetic':undefined,fetcher:async()=>{requests++;}});
  assert.equal((await handler(new Request('https://test.invalid'))).status,401);
  assert.equal((await handler(new Request('https://test.invalid',{method:'POST',headers:{'x-hwmt-runner-secret':'wrong'}}))).status,401);
  assert.equal((await handler(new Request('https://test.invalid',{method:'POST',headers:{'x-hwmt-runner-secret':'synthetic'}}))).status,503);
  assert.equal(requests,0);
});
test('HTTP adapter uses dedicated embedding key, ignores request content, redacts provider errors',async()=>{
  const values={HWMT_RUNNER_SECRET:'synthetic',SUPABASE_SECRET_KEYS:'{"default":"sb_secret_synthetic"}',SUPABASE_URL:'https://test.invalid',OPENAI_EMBEDDING:'dedicated-synthetic'};
  let claims=0;let failure;
  const handler=createHandler({env:n=>values[n],fetcher:async(url,options)=>{
    const body=JSON.parse(options.body);
    if(url.includes('api.openai.com')){assert.equal(options.headers.Authorization,'Bearer dedicated-synthetic');assert.equal(body.model,MODEL);return new Response('PRIVATE ERROR',{status:429});}
    if(url.endsWith('claim_journal_embedding'))return Response.json(claims++===0?job:null);
    if(url.endsWith('fail_journal_embedding'))failure=body;
    return Response.json(true);
  }});
  const response=await handler(new Request('https://test.invalid',{method:'POST',headers:{'x-hwmt-runner-secret':'synthetic'},body:'{"user_id":"attacker","text":"ignored"}'}));
  assert.equal(response.status,200);assert.equal(failure.p_code,'provider_rate_limit');assert.equal(failure.p_owner,'owner');assert.ok(!(await response.text()).includes('PRIVATE'));
});
test('failed database checkpoint/failure handling leaves work recoverable via lease',async()=>{
  const handler=createHandler({env:n=>({HWMT_RUNNER_SECRET:'synthetic',SUPABASE_SERVICE_ROLE_KEY:'synthetic',SUPABASE_URL:'https://test.invalid',OPENAI_EMBEDDING:'dedicated'})[n],fetcher:async()=>new Response('',{status:500})});
  const response=await handler(new Request('https://test.invalid',{method:'POST',headers:{'x-hwmt-runner-secret':'synthetic'}}));
  assert.equal(response.status,503);assert.deepEqual(await response.json(),{state:'worker_unavailable'});
});
