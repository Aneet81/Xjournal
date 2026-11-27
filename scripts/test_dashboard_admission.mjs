// Run the actual dashboard authorization code with isolated DOM/Auth seams; no network.
import fs from 'node:fs/promises';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const source=(await fs.readFile(new URL('../admin/app.js',import.meta.url),'utf8')).replace(/^import .*;\n/gm,'');
for(const [gate,allowed] of [[false,false],[true,true],[null,false]]){
 const nodes=new Map();const node=()=>({hidden:false,textContent:'',classList:{add(){},remove(){}},addEventListener(){},replaceChildren(){},append(){}});
 const get=id=>{if(!nodes.has(id))nodes.set(id,node());return nodes.get(id)};
 const calls=[];let loads=0,signedOut=0;
 const client={auth:{getUser:async()=>({data:{user:{id:'synthetic-user',email:'synthetic@example.invalid'}}}),signOut:async()=>{signedOut++},onAuthStateChange(){}},rpc:async name=>{calls.push(name);return gate===null?{error:{message:'Unavailable'}}:{data:gate}}};
 const context=vm.createContext({URLSearchParams,AbortController,sessionStorage:{},location:{hash:'',pathname:'/'},history:{replaceState(){}},config:{},window:{supabase:{createClient:()=>client}},document:{hidden:false,getElementById:get,createElement:node,body:node(),addEventListener(){}},loadOverview:async()=>{loads++;return {counts:[0,0,0,0],sessions:[],jobs:[],settings:null}},journalDate:()=>'',timestamp:()=>'',schedule:()=>['',''],setTimeout:()=>0,clearTimeout(){},setInterval(){}});
 await vm.runInContext('(async()=>{'+source+'})()',context);
 assert.deepEqual(calls,['is_legacy_dashboard_user']);assert.equal(loads,allowed?1:0);assert.equal(get('dashboard').hidden,!allowed);assert.equal(signedOut,allowed?0:1);
}
console.log('PASS: actual dashboard uses separate gate; verified customer/missing gate denied; restricted dashboard user admitted');
