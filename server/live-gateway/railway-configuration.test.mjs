import test from 'node:test'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {pathToFileURL} from 'node:url'
// Local SDK resolution only; no Railway API, credentials, plan/apply or provider call.
const sdk=process.env.JOURNAL_RAILWAY_IAC_SDK
const source=await readFile(new URL('../../.railway/railway.ts',import.meta.url),'utf8')
test('Railway authoring has no automatic deployment or migration runner',()=>{
 assert.ok(!source.includes('preDeployCommand: ["'))
 assert.ok(!source.includes('railway.json'))
 assert.ok(!source.includes('service("Postgres"'))
})
test('pinned Railway SDK evaluates the actual two-region shared-service definition',{skip:!sdk},async()=>{
 const api=await import(pathToFileURL(sdk))
 const linked=source.replace('"railway/iac"',JSON.stringify(pathToFileURL(sdk).href))
 const {default:definition}=await import('data:text/javascript;base64,'+Buffer.from(linked).toString('base64'))
 const ctx=api.createRailwayContext({projectId:'7fd2f655-f144-443d-aa70-26a8e6ee384f',environmentId:'1af6f522-2737-4d4c-9899-f118af73bdd3',environment:'production'})
 assert.throws(()=>definition(api.createRailwayContext({projectId:'wrong'})))
 const graph=definition(ctx);assert.equal(graph.name,'mellow-enjoyment');assert.equal(graph.resources.length,2)
 assert.deepEqual(graph.resources.map(s=>s.name),['Xjournal','Xjournal Watchdog'])
 const domains=[]
 for(const s of graph.resources){
  assert.equal(s.build.builder,'DOCKERFILE');assert.equal(s.variables.RAILWAY_DOCKERFILE_PATH.value,'server/live-gateway/Dockerfile');assert.equal(s.build.dockerfilePath,'server/live-gateway/Dockerfile')
  assert.equal(s.deploy.healthcheckPath,'/healthz');assert.equal(s.deploy.sleepApplication,false)
  assert.deepEqual(s.deploy.limitOverride,{containers:{cpu:1,memoryBytes:536870912}})
  assert.equal(s.deploy.drainingSeconds,900);assert.deepEqual(s.deploy.preDeployCommand,[])
  const regions=Object.keys(s.deploy.multiRegionConfig);assert.equal(regions.length,1);domains.push(regions[0])
  assert.equal(s.variables.SUPABASE_SERVICE_ROLE_KEY.type,'sharedReference')
  assert.equal(s.variables.JOURNAL_SERVICE_HOST_GROUP.value,'railway:'+regions[0])
  assert.equal(s.volumeMounts,undefined)
 }
 assert.notEqual(domains[0],domains[1])
})
