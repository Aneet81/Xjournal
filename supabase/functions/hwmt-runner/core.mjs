import { planRequest } from './pagination.mjs';
import { HWMT_SYSTEM_PROMPT, HWMT_RESPONSE_RULES } from './prompt.mjs';

// Pure worker logic. No credentials, logging or network access in this module.
const encoder = new TextEncoder();
const hash = async text => [...new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(text)))].map(b=>b.toString(16).padStart(2,'0')).join('');
export class Held extends Error {}
export async function prepare(claim, limits={}) {
  const {job,settings,sessions = []}=claim;
  const typed = claim.typedJournal ?? [];
  if((!sessions.length && !typed.length) || !Number.isInteger(settings.word_threshold) || settings.word_threshold<1200) throw new Held('invalid_job');
  let originalBytes=0;
  for(const value of [...sessions.map(row=>row.payload?.transcript),...typed.map(row=>row.text)]) {
    if(typeof value!=='string')throw new Held('invalid_source');
    originalBytes+=encoder.encode(value).length;
    if(originalBytes>8*1024*1024)throw new Held('capacity_requires_review');
  }
  const excerpts=[]; const originals=[]; let words=0,turnCount=0;
  for(const row of sessions) {
    const p=row.payload;
    if(p.schemaVersion!==4 || !['ended','interrupted'].includes(p.state) || p.revision!==row.revision || p.dayKey!==job.day_key) throw new Held('invalid_source');
    const bytes=encoder.encode(p.transcript); const offset=p.recoveryStartUTF8;
    let live=p.transcript,recovery=null;
    if(offset!==undefined && offset!==null) {
      if(!Number.isInteger(offset)||offset<0||offset>bytes.length||(offset>0&&bytes[offset-1]!==10))throw new Held('invalid_recovery');
      const decoder=new TextDecoder('utf-8',{fatal:true});
      live=decoder.decode(bytes.slice(0,Math.max(0,offset-1))); recovery=decoder.decode(bytes.slice(offset));
    }
    const groups=[]; let lineByteOffset=0;
    for(const line of live ? live.split('\n') : []) {
      if(line.startsWith('User: '))groups.push({speaker:'user',text:line.slice(6),rawStartUTF8:lineByteOffset+6});
      else if(line.startsWith('Assistant: '))groups.push({speaker:'assistant',text:line.slice(11),rawStartUTF8:lineByteOffset+11});
      else if(groups.length)groups.at(-1).text+='\n'+line;
      else throw new Held('invalid_labels');
      if(turnCount+groups.length>20000)throw new Held('capacity_requires_review');
      lineByteOffset+=encoder.encode(line).length+1;
    }
    if(recovery)groups.push({speaker:'user',text:recovery,recovery:true,rawStartUTF8:offset});
    turnCount+=groups.length;if(turnCount>20000)throw new Held('capacity_requires_review');
    const turns=[];
    for(const [i,g] of groups.entries()) {
      if(!g.text.length)continue;
      const source={sessionID:p.conversationID,revision:row.revision,turnID:`backend-script:${i}`,speaker:g.speaker,startUTF8:0,endUTF8:encoder.encode(g.text).length,sha256:await hash(g.text),isNew:g.speaker==='user',advances:true,origin:g.recovery?'confirmed_recovered_audio':'gpt_live_caption'};
      const sourceID=`${source.sessionID}/${source.turnID}/0-${source.endUTF8}/${source.sha256}`;
      const rawStartUTF8=g.rawStartUTF8;
      let at=rawStartUTF8;const wordStarts=[];
      if(g.speaker==='user')for(const segment of new Intl.Segmenter('en',{granularity:'word'}).segment(g.text)) {
        if(segment.isWordLike)wordStarts.push(at);at+=encoder.encode(segment.segment).length;
      }
      excerpts.push({source,sourceID,text:g.text,originalKey:p.conversationID,rawStartUTF8,rawEndUTF8:rawStartUTF8+encoder.encode(g.text).length,wordStarts});
      turns.push({sourceID,speaker:g.speaker,turnIndex:i,origin:source.origin});
      if(g.speaker==='user')words+=wordStarts.length;
    }
    originals.push({kind:'talk',sessionID:p.conversationID,state:p.state,startedAt:p.startedAt,endedAt:p.endedAt??null,text:p.transcript,recoveryStartUTF8:p.recoveryStartUTF8 ?? null,turns});
  }
  const typedIDs=new Set();
  for(const entry of typed) {
    if(typeof entry.id!=='string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(entry.id)
      || typedIDs.has(entry.id.toLowerCase()) || typeof entry.text!=='string' || !entry.text.trim() || !Number.isFinite(entry.createdAt))throw new Held('invalid_typed_source');
    typedIDs.add(entry.id.toLowerCase());
    const source={sessionID:entry.id,revision:1,turnID:'typed-journal',speaker:'user',startUTF8:0,endUTF8:encoder.encode(entry.text).length,sha256:await hash(entry.text),isNew:true,advances:true,origin:'typed_journal'};
    const sourceID=`${source.sessionID}/${source.turnID}/0-${source.endUTF8}/${source.sha256}`;
    let at=0;const wordStarts=[];
    for(const segment of new Intl.Segmenter('en',{granularity:'word'}).segment(entry.text)) {
      if(segment.isWordLike)wordStarts.push(at);at+=encoder.encode(segment.segment).length;
    }
    excerpts.push({source,sourceID,text:entry.text,originalKey:sourceID,rawStartUTF8:0,rawEndUTF8:source.endUTF8,wordStarts});
    originals.push({kind:'typed_journal',sourceID,createdAt:entry.createdAt,text:entry.text});
    words+=wordStarts.length;
  }
  originals.sort((a,b)=>(a.startedAt??a.createdAt)-(b.startedAt??b.createdAt));
  const previous=claim.finding?.hwmt;
  if(previous?.reviewRequired||previous?.pending)throw new Held('source_review');
  const state=previous ? structuredClone(previous) : {version:1,owner:`account:${job.user_id}`,epoch:0,displayEpoch:0,enrolledSessions:[],legacy:{...(claim.finding?.connection!==undefined?{connection:claim.finding.connection}:{}),health:claim.finding?.health??'',wealth:claim.finding?.wealth??'',mood:claim.finding?.mood??'',time:claim.finding?.time??''},batches:[],heldJobs:[],reviewRequired:false};
  if(state.owner.toLowerCase()!==`account:${job.user_id}`)throw new Held('owner_mismatch');
  const prior=state.batches.filter(b=>b.epoch===state.displayEpoch).flatMap(b=>b.findings);
  const replaced=new Set(prior.flatMap(x=>x.replaces)); const active=prior.filter(x=>!replaced.has(x.id));
  const evidence={type:'object',additionalProperties:false,properties:{sourceIndex:{type:'integer',minimum:0,maximum:0}},required:['sourceIndex']};
  const item={type:'object',additionalProperties:false,properties:{pillar:{type:'string',enum:['health','wealth','mood','time','connection']},text:{type:'string'},evidence:{type:'array',items:evidence},replaces:{type:'array',items:{type:'string'}}},required:['pillar','text','evidence','replaces']};
  const body={model:'gpt-6-luna',store:false,reasoning:{effort:'low'},max_output_tokens:3000,
    instructions:HWMT_SYSTEM_PROMPT+'\n\n'+HWMT_RESPONSE_RULES,
    input:'',
    text:{format:{type:'json_schema',name:'journal_hwmt_batch',strict:true,schema:{type:'object',additionalProperties:false,properties:{findings:{type:'array',items:item}},required:['findings']}}}};
  return await planRequest(claim,{template:body,state,excerpts,originals,words,active,eligible:words>0&&(claim.due||words>=settings.word_threshold)},{hash,Held,...limits});
}
export function commit(claim, prepared, answer, date=new Date()) {
  if(!answer||!Array.isArray(answer.findings)||answer.findings.length>16)throw new Held('invalid_output');
  const findings=answer.findings.map((f,i)=>{
    if(!['health','wealth','mood','time','connection'].includes(f.pillar)||typeof f.text!=='string'||!f.text.trim()||encoder.encode(f.text).length>2000||!Array.isArray(f.evidence)||!f.evidence.length||f.evidence.length>8||!Array.isArray(f.replaces))throw new Held('invalid_output');
    const resolvedEvidence=f.evidence.map(e=>{
      const x=e.sourceIndex!==undefined
        ? (Number.isInteger(e.sourceIndex)&&e.sourceIndex>=0 ? prepared.excerpts.filter(x=>x.source.speaker==='user'&&x.text.trim())[e.sourceIndex] : undefined)
        : prepared.excerpts.find(x=>x.sourceID===e.sourceID);
      if(!x)throw new Held(`invalid_evidence_${f.pillar}_unknown_source`);
      if(x.source.speaker!=='user')throw new Held(`invalid_evidence_${f.pillar}_assistant_source`);
      if(e.quote!==undefined && (typeof e.quote!=='string'||!e.quote.trim()))throw new Held(`invalid_evidence_${f.pillar}_missing_quote`);
      if(e.quote!==undefined && !x.text.includes(e.quote))throw new Held(`invalid_evidence_${f.pillar}_quote_mismatch`);
      const quote=e.quote??x.text;
      if(!quote.trim())throw new Held(`invalid_evidence_${f.pillar}_missing_quote`);
      return {sourceID:x.sourceID,quote};
    });
    if(new Set(f.replaces).size!==f.replaces.length||f.replaces.some(id=>!prepared.active.some(p=>p.id===id&&p.pillar===f.pillar)))throw new Held('invalid_replacement');
    return {...f,evidence:resolvedEvidence,id:`${prepared.batchID??claim.job.id}:${i}`};
  });
  if(findings.filter(f=>f.pillar==='connection').length>1)throw new Held('invalid_connection');
  const state=structuredClone(prepared.state);
  const stamp=date.valueOf()/1000-978307200; // Swift Date's reference epoch.
  state.batches.push({id:prepared.batchID??claim.job.id,day:claim.job.day_key,owner:state.owner,epoch:state.epoch,createdAt:stamp,sourceRanges:prepared.excerpts.map(x=>x.source),userWords:prepared.pageWords??prepared.words,findings,model:'gpt-6-luna',...(prepared.totalParts>1?{chainID:claim.job.id}:{}),previousBatchIDs:prepared.previousBatchIDs??[],contextComplete:prepared.contextComplete??true});
  state.enrolledSessions=[...new Set([...state.enrolledSessions,...(claim.sessions??[]).map(s=>s.payload.conversationID)])];
  const all=state.batches.filter(b=>b.epoch===state.displayEpoch).flatMap(b=>b.findings);const replaced=new Set(all.flatMap(f=>f.replaces));
  const payload={...claim.finding,date:claim.finding?.date??claim.sessions?.[0]?.payload.startedAt??claim.typedJournal?.[0]?.createdAt,createdAt:stamp,hwmt:state};
  for(const p of ['health','wealth','mood','time'])payload[p]=[state.legacy[p],...all.filter(f=>f.pillar===p&&!replaced.has(f.id)).map(f=>f.text)].filter(Boolean).join('\n\n');
  payload.connection=all.filter(f=>f.pillar==='connection'&&!replaced.has(f.id)).at(-1)?.text??claim.finding?.connection??state.legacy.connection;
  return payload;
}
export async function runOne({rpc,respond,now,limits}) {
  const claim=await rpc('claim_hwmt_backend',{});if(!claim)return {state:'idle'};
  const params={p_owner:claim.job.user_id,p_id:claim.job.id,p_lease:claim.job.lease};
  try {
    const prepared=await prepare(claim,limits);
    if(prepared.words===0){await rpc('finish_hwmt_backend',{...params,p_state:'held',p_error:'no_user_speech'});return {state:'held'};}
    if(!prepared.eligible){await rpc('finish_hwmt_backend',{...params,p_state:'waiting'});return {state:'waiting'};}
    if(claim.settings.ai_consent_version!==1 || !claim.settings.ai_consent_at || !claim.settings.ai_consent_id || await rpc('hwmt_ai_sharing_allowed',{p_owner:claim.job.user_id,p_consent_id:claim.settings.ai_consent_id})!==true) {
      await rpc('finish_hwmt_backend',{...params,p_state:'waiting'}); return {state:'permission_required'};
    }
    const generation=claim.job.deletion_generation;
    const current=()=>rpc('hwmt_deletion_job_current',{...params,p_generation:generation});
    if(!Number.isSafeInteger(generation) || generation<0 || await current()!==true)return {state:'held'};
    const answer=await respond(prepared.body,prepared.batchID??claim.job.id);
    if(await current()!==true)return {state:'held'};
    if(await rpc('hwmt_ai_sharing_allowed',{p_owner:claim.job.user_id,p_consent_id:claim.settings.ai_consent_id})!==true) {
      await rpc('finish_hwmt_backend',{...params,p_state:'waiting'}); return {state:'permission_required'};
    }
    const payload=commit(claim,prepared,answer,now?.()??new Date());
    if(!prepared.last) {
      const progress={version:1,planHash:prepared.planHash,nextPart:prepared.part+1,totalParts:prepared.totalParts,payload};
      const saved=await rpc('checkpoint_hwmt_backend',{...params,p_expected_part:prepared.part,p_progress:progress});
      return {state:saved?'continuing':'held'};
    }
    const saved=await rpc('finish_hwmt_backend',{...params,p_state:'complete',p_payload:payload});
    return {state:saved?'complete':'held'};
  }catch(error){
    await rpc('finish_hwmt_backend',{...params,p_state:error instanceof Held?'held':'failed',p_error:error instanceof Held?error.message:'provider_or_transport'});
    return {state:error instanceof Held?'held':'failed'};
  }
}

// A bounded tick drains independent work concurrently; one failed account cannot cancel others.
export async function runTick(dependencies,{concurrency=4}={}) {
  if(!Number.isInteger(concurrency)||concurrency<1||concurrency>4)throw new Held('invalid_tick_capacity');
  const results=await Promise.allSettled(Array.from({length:concurrency},()=>runOne(dependencies)));
  const counts={};
  for(const r of results) {const state=r.status==='fulfilled'?r.value.state:'worker_unavailable';counts[state]=(counts[state]??0)+1;}
  const state=['complete','continuing','failed','held','permission_required','waiting','idle','worker_unavailable'].find(s=>counts[s]);
  return {state,counts};
}
