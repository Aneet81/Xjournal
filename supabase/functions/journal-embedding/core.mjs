export const MODEL = 'text-embedding-3-small';
export const DIMENSIONS = 1536;

export function parseEmbeddings(envelope, chunks) {
  if (envelope?.model !== MODEL || !Array.isArray(envelope.data) || envelope.data.length !== chunks.length) {
    throw new Error('provider_output');
  }
  const indexes = new Set();
  const vectors = envelope.data.map(row => {
    if (!Number.isInteger(row.index) || row.index < 0 || row.index >= chunks.length || indexes.has(row.index) ||
        !Array.isArray(row.embedding) || row.embedding.length !== DIMENSIONS ||
        !row.embedding.every(x => typeof x === 'number' && Number.isFinite(x))) throw new Error('provider_output');
    indexes.add(row.index);
    return {part: chunks[row.index].part, embedding: row.embedding};
  });
  return vectors.sort((a, b) => a.part - b.part);
}

export async function runTick({rpc, embed, now = () => Date.now()}) {
  const started = now();
  await rpc('reconcile_journal_embeddings', {});
  let completed = 0;
  // One bounded batch per lease; partial success is durable and does not consume the retry limit.
  for (let n = 0; n < 4 && now() - started < 45000; n++) {
    const job = await rpc('claim_journal_embedding', {});
    if (!job) break;
    const params = {p_owner: job.user_id, p_day: job.day_key, p_lease: job.lease};
    try {
      if (!await rpc('journal_embedding_current', params)) continue;
      const response = await embed({model: MODEL, encoding_format: 'float', dimensions: DIMENSIONS,
        input: job.chunks.map(x => x.content)});
      const vectors = parseEmbeddings(response, job.chunks);
      if (await rpc('finish_journal_embedding', {...params, p_vectors: vectors})) completed++;
    } catch (error) {
      // Database failure here leaves a lease that expires; no payload/provider error text enters logs.
      await rpc('fail_journal_embedding', {...params, p_code: safeCode(error)});
    }
  }
  return {state: 'processed', batches: completed};
}
export function safeCode(error) {
  return ['provider_rate_limit', 'provider_auth', 'provider_http', 'provider_output'].includes(error?.message)
    ? error.message : 'worker_failure';
}

export function createHandler({env, fetcher = fetch}) {
  return async request => {
    // Reuse the existing private scheduler credential; never accept caller account IDs or text.
    const expected = env('HWMT_RUNNER_SECRET');
    if (request.method !== 'POST' || !expected || request.headers.get('x-hwmt-runner-secret') !== expected) {
      return new Response('Unauthorized', {status: 401});
    }
    let keys;
    try { keys = JSON.parse(env('SUPABASE_SECRET_KEYS') ?? '{}'); } catch { return Response.json({state:'configuration_required'}, {status:503}); }
    const admin = keys.default ?? env('SUPABASE_SERVICE_ROLE_KEY');
    const endpoint = env('SUPABASE_URL');
    const key = env('OPENAI_EMBEDDING');
    if (!admin || !endpoint || !key) return Response.json({state:'configuration_required'}, {status:503});
    const rpc = async (name, params) => {
      const headers = {apikey: admin, 'Content-Type':'application/json',
        ...(!admin.startsWith('sb_secret_') ? {Authorization:`Bearer ${admin}`} : {})};
      const response = await fetcher(`${endpoint}/rest/v1/rpc/${name}`, {method:'POST', headers,
        body:JSON.stringify(params), signal:AbortSignal.timeout(15000)});
      if (!response.ok) throw new Error('database_request_failed');
      return response.json();
    };
    const embed = async body => {
      const response = await fetcher('https://api.openai.com/v1/embeddings', {method:'POST',
        headers:{Authorization:`Bearer ${key}`, 'Content-Type':'application/json'},
        body:JSON.stringify(body), signal:AbortSignal.timeout(30000)});
      if (!response.ok) throw new Error(response.status === 429 ? 'provider_rate_limit' :
        [401,403].includes(response.status) ? 'provider_auth' : 'provider_http');
      return response.json();
    };
    try { return Response.json(await runTick({rpc, embed})); }
    catch { return Response.json({state:'worker_unavailable'}, {status:503}); }
  };
}
