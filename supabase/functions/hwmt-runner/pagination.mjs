// Lossless input windows. Originals stay in their existing journal/session rows.
const enc=new TextEncoder(),dec=new TextDecoder('utf-8',{fatal:true});
const bytes=x=>enc.encode(x).length;
const active=state=>{const all=state.batches.filter(b=>b.epoch===state.displayEpoch).flatMap(b=>b.findings);const removed=new Set(all.flatMap(f=>f.replaces));return all.filter(f=>!removed.has(f.id));};
const canonical=value=>JSON.stringify(value,(_,v)=>v&&typeof v==='object'&&!Array.isArray(v)?Object.fromEntries(Object.keys(v).sort().map(k=>[k,v[k]])):v);
function lowerBound(a,n){let l=0,r=a.length;while(l<r){const m=(l+r)>>>1;if(a[m]<n)l=m+1;else r=m;}return l;}
const refID=s=>`${s.sessionID}/${s.turnID}/${s.startUTF8}-${s.endUTF8}/${s.sha256}`;
function priorContext(claims,maxBytes) {
 const result=[];let used=0;
 for(const c of [...claims].reverse()) {const item={id:c.id,pillar:c.pillar,text:c.text};const n=bytes(JSON.stringify(item));if(used+n>maxBytes)break;result.unshift(item);used+=n;}
 return {items:result,omitted:claims.length-result.length};
}
function requestBody(template,day,batch,sources,excerpts,claims,window) {
 const users=excerpts.filter(x=>x.source.speaker==='user'&&x.text.trim());
 const indexes=new Map(users.map((x,i)=>[x.sourceID,i]));
 const inputSources=sources.map(s=>{
  const {sourceID,turns,...original}=s;
  return {...original,...(turns?{turns:turns.map(({sourceID,...t})=>({...t,...(indexes.has(sourceID)?{sourceIndex:indexes.get(sourceID)}:{})}))}:{sourceIndex:indexes.get(sourceID)})};
 });
 const prior=priorContext(claims,48000);
 const body=structuredClone(template);
 body.input=JSON.stringify({day,batch,prior:prior.items,priorContextOmitted:prior.omitted,sources:inputSources,...(window?{window}:{})});
 const evidence=body.text.format.schema.properties.findings.items.properties.evidence.items;
 evidence.properties={sourceIndex:{type:'integer',minimum:0,maximum:Math.max(0,users.length-1)}};
 evidence.required=['sourceIndex'];
 return {body,omitted:prior.omitted};
}
export async function planRequest(claim,base,{hash,Held,maxBytes=380000,pieceBytes=16384}={}) {
 if(!Number.isInteger(maxBytes)||maxBytes<8192||!Number.isInteger(pieceBytes)||pieceBytes<64)throw new Held('invalid_capacity');
 const fingerprint=await hash(JSON.stringify({version:1,job:claim.job.id,revision:claim.job.finding_revision??0,
  prompt:base.template.instructions,limits:[maxBytes,pieceBytes],sources:await Promise.all(base.originals.map(async s=>({
   key:s.sessionID??s.sourceID,kind:s.kind,hash:await hash(s.text),start:s.startedAt??s.createdAt}))),prior:base.active.map(x=>({id:x.id,pillar:x.pillar,text:x.text}))}));
 const progress=claim.job.progress;
 if(progress && (progress.version!==1||progress.planHash!==fingerprint||!Number.isInteger(progress.nextPart)||progress.nextPart<1
    ||!Number.isInteger(progress.totalParts)||progress.nextPart>=progress.totalParts||!progress.payload?.hwmt))throw new Held('continuation_changed');
 const state=progress?structuredClone(progress.payload.hwmt):base.state;
 if(state.owner!==base.state.owner||state.reviewRequired||state.pending)throw new Held('continuation_changed');
 // Saved progress is private job state, never a replacement original transcript.
 if(progress) {
  const old=base.state.batches,more=state.batches;
  if(more.length<old.length||old.some((b,i)=>canonical(b)!==canonical(more[i])))throw new Held('continuation_changed');
 }
 const claims=active(state);
 const initial=requestBody(base.template,claim.job.day_key,claim.job.id,base.originals,base.excerpts,claims);
 let pages;
 if(bytes(JSON.stringify(initial.body))<=maxBytes&&!progress)pages=[{sources:base.originals,excerpts:base.excerpts,words:base.words}];
 else {
  pages=[];const byKey=new Map();
  for(const x of base.excerpts){if(!byKey.has(x.originalKey))byKey.set(x.originalKey,[]);byKey.get(x.originalKey).push(x);}
  for(const original of base.originals) {
   const raw=enc.encode(original.text),key=original.sessionID??original.sourceID;
   const refs=byKey.get(key)??[];
   let start=0,refOffset=0;
   while(start<raw.length) {
    let end=Math.min(raw.length,start+pieceBytes);
    while(end<raw.length&&(raw[end]&0xc0)===0x80)end--;
    if(end<=start)throw new Held('invalid_capacity');
    const piece=dec.decode(raw.slice(start,end));const excerpts=[];let words=0;
    while(refOffset<refs.length&&refs[refOffset].rawEndUTF8<=start)refOffset++;
    for(let ref=refOffset;ref<refs.length&&refs[ref].rawStartUTF8<end;ref++) {
     const x=refs[ref];
     const a=Math.max(start,x.rawStartUTF8),b=Math.min(end,x.rawEndUTF8);if(a>=b)continue;
     const text=dec.decode(raw.slice(a,b));
     const source={...x.source,startUTF8:a-x.rawStartUTF8,endUTF8:b-x.rawStartUTF8,sha256:await hash(text)};
     excerpts.push({source,sourceID:refID(source),text});
     words+=lowerBound(x.wordStarts??[],b)-lowerBound(x.wordStarts??[],a);
    }
    // These byte intervals partition the ORIGINAL stored source, including all labels/whitespace.
    const {text,turns,sourceID,...metadata}=original;
    const segment={...metadata,kind:original.kind,originalKey:key,startUTF8:start,endUTF8:end,text:piece,
      turns:excerpts.map(x=>({sourceID:x.sourceID,speaker:x.source.speaker,turnID:x.source.turnID,origin:x.source.origin}))};
    // A typed segment still exposes the same indexed passage interface as dialogue.
    pages.push({sources:[segment],excerpts,words});start=end;
   }
  }
 }
 if(!pages.length)throw new Held('invalid_source');
 if(pages.length>10000)throw new Held('capacity_requires_review');
 if(progress && progress.totalParts!==pages.length)throw new Held('continuation_changed');
 const part=progress?.nextPart??0,last=part===pages.length-1;
 if(part>=pages.length)throw new Held('continuation_changed');
 const batchID=pages.length===1||last?claim.job.id:await hash(`${claim.job.id}:part:${part}`);
 const page=pages[part];
 const previousBatchIDs=state.batches.filter(b=>b.chainID===claim.job.id).map(b=>b.id);
 const request=requestBody(base.template,claim.job.day_key,batchID,page.sources,page.excerpts,claims,pages.length>1?{index:part,total:pages.length,contextComplete:false}:undefined);
 if(bytes(JSON.stringify(request.body))>maxBytes)throw new Held('capacity_metadata_requires_review');
 return {...base,state,active:claims,body:request.body,excerpts:page.excerpts,pageWords:page.words,batchID,
  contextComplete:pages.length===1&&request.omitted===0,previousBatchIDs,planHash:fingerprint,part,totalParts:pages.length,last,
  // Nonpersisted byte-coverage metadata is used by offline losslessness tests.
  pages};
}
