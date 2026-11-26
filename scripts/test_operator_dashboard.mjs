import assert from 'node:assert/strict';
import { loadOverview, setAccess, timestamp } from '../admin/data.js';
const id='11111111-1111-4111-8111-111111111111';
const overview={checked_at:'2026-11-26T17:00:00Z',accounts:2,approved_accounts:1,journal_days:3,saved_talks:4,jobs_needing_attention:0,billing:null,live_devices:null};
const user={id,email:'synthetic@example.invalid',allowed:true,confirmed:true,created_at:overview.checked_at};
function client(overrides={}) {
 const calls=[];
 return { calls,rpc(name,args){ calls.push({name,args}); const result=overrides[name]??{data:name==='app_operator_overview'?overview:name==='app_operator_accounts'?[user]:{id,allowed:false},error:null};return {abortSignal(){return this},then(resolve){return Promise.resolve(result).then(resolve)}}; } };
}
const c=client(), abort=new AbortController();
assert.equal((await loadOverview(c,abort.signal)).users[0].email,user.email);
assert.deepEqual(c.calls.map(c=>c.name),['app_operator_overview','app_operator_accounts']);
assert.deepEqual(c.calls[1].args,{p_after:null,p_limit:50});
await loadOverview(c,abort.signal,id);assert.equal(c.calls.at(-1).args.p_after,id);
await assert.rejects(()=>loadOverview(client({app_operator_overview:{data:{...overview,accounts:null},error:null}}),abort.signal));
assert.equal((await loadOverview(client({app_operator_accounts:{data:[{...user,email:null}],error:null}}),abort.signal)).users[0].email,null);
await assert.rejects(()=>loadOverview(client({app_operator_accounts:{data:[{...user,allowed:null}],error:null}}),abort.signal));
await assert.rejects(()=>loadOverview(client({app_operator_overview:{data:null,error:{code:'42501'}}}),abort.signal),e=>e.code==='42501');
assert.deepEqual(await setAccess(c,user,false,abort.signal),{id,allowed:false});
assert.deepEqual(c.calls.at(-1).args,{p_user_id:id,p_allowed:false,p_expected:true});
await assert.rejects(()=>setAccess(client({app_operator_set_access:{data:{id,allowed:true},error:null}}),user,false,abort.signal));
assert.equal(timestamp(null),'Not available');
console.log('PASS operator client: protected RPCs only, pagination, invalid/denied responses, access CAS and unconfirmed writes');
