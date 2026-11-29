// Fixed Responses destination; no client-selected URL, credentials, tools or background jobs.
const policies={organization:{model:'gpt-6-luna',names:['full_session_journal'],output:65536},
 dayMemoryEvidence:{model:'gpt-4o-mini',names:['single_day_memory'],output:1800},
 reflection:{model:'gpt-6-luna',names:['journal_hwmt_batch','mirror_daily_finding'],output:8192},
 // Retained deployed wire contract only; the current app has no legacy client/writer.
 legacyOrganization:{model:'gpt-4o-mini',names:['journal_sections'],output:4000}};
export function validResponseRequest(body,operation) {
 const p=Object.hasOwn(policies,operation)?policies[operation]:null;if(!p||!body||typeof body!=='object'||Array.isArray(body))return false;
 const allowed=new Set(['model','store','instructions','input','text','max_output_tokens','reasoning']);
 if(Object.keys(body).some(k=>!allowed.has(k))||body.model!==p.model||body.store!==false||typeof body.instructions!=='string'||!body.instructions.length)return false;
 if(typeof body.input!=='string')return false;
 const f=body.text?.format;
 if(!f||f.type!=='json_schema'||f.strict!==true||typeof f.schema!=='object'||!p.names.includes(f.name))return false;
 if(body.max_output_tokens!==undefined&&(!Number.isSafeInteger(body.max_output_tokens)||body.max_output_tokens<1||body.max_output_tokens>p.output))return false;
 if(body.reasoning!==undefined&&(!body.reasoning||typeof body.reasoning!=='object'||Object.keys(body.reasoning).length!==1||body.reasoning.effort!=='low'))return false;
 return true;
}

// Existing callers use UUID attempts or the deterministic retained HWMT SHA-256 job ID.
export function validRequestID(value) {
 return typeof value === 'string' && (/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value) || /^[a-f0-9]{64}$/i.test(value));
}
