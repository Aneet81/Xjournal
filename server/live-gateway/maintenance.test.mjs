import test from 'node:test'
import assert from 'node:assert/strict'
import {maintenanceResponse} from '../../supabase/operations/pr66-maintenance/handler.mjs'

test('maintenance denies every request without reading content or making external requests',async()=>{
  const original=globalThis.fetch
  globalThis.fetch=()=>{throw Error('Maintenance must never dispatch')}
  try {
    for(const method of ['POST','GET','OPTIONS','DELETE']) {
      const request=new Proxy({}, {get(){throw Error('Maintenance must not inspect requests')}})
      const response=maintenanceResponse(request)
      assert.equal(response.status,503,method)
      assert.equal(response.headers.get('Cache-Control'),'no-store')
      assert.equal(response.headers.get('Retry-After'),'300')
      assert.deepEqual(await response.json(),{error:'AI services are temporarily unavailable. Your saved work is retained.'})
    }
  } finally {globalThis.fetch=original}
})
