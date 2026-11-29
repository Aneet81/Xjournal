// Uniform operational hold only. No imports, credentials, body reads or external work.
export function maintenanceResponse() {
  return new Response(JSON.stringify({error:'AI services are temporarily unavailable. Your saved work is retained.'}), {
    status:503,
    headers:{'Content-Type':'application/json','Cache-Control':'no-store','Retry-After':'300'},
  })
}
