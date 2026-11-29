import { openAIHeaders } from "../_shared/openai-project.mjs"
import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, sameTalkAccess, validBearer } from "../_shared/talk-access.mjs"
import { validResponseRequest, validRequestID } from "../_shared/ai-request.mjs"

// Typed organization, evidence selection and explicit journal refresh all use the
// same authenticated server transport. Never accept a destination or provider key.
export function createHandler({ supabaseURL, publishableKey, openAIKey,
  providerEnabled = false, rpc, fetcher = fetch }) {
  const base = new URL(supabaseURL)
  if (!publishableKey || (providerEnabled === true && !openAIKey)) throw Error("Journal AI configuration unavailable")
  return async request => {
    if (request.method !== "POST") return json(405, { error: "Use POST" })
    const authorization = request.headers.get("Authorization")
    if (!validBearer(authorization)) return json(401, { error: "Sign in to use journal AI" })
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(300_000)])
    const headers = { Authorization: authorization, apikey: publishableKey }
    let grant, token
    const identity = () => ({ p_owner: grant.owner, p_session: grant.sessionID, p_consent: grant.consentID })
    try {
      const access = await checkTalkAccess(base, headers, signal, fetcher)
      if (!access.grant) return json(access.status, { error: "Journal AI unavailable" })
      grant = access.grant
      if (request.headers.has("Origin") || request.headers.get("Content-Type") !== "application/json" || request.headers.has("Content-Encoding")) return json(400, { error: "Invalid journal request" })
      const url = new URL(request.url)
      const route = url.pathname.match(/^(?:\/functions\/v1)?\/journal-ai(?:\/(organization|reflection|dayMemoryEvidence|legacyOrganization))?$/)
      if (!route) return json(400, { error: "Invalid journal route" })
      const priorOperation = route[1]
      const selected = request.headers.get("X-Journal-Operation")
      if (url.search || (selected && priorOperation && selected !== priorOperation)) return json(400, { error: "Invalid journal route" })
      const operation = selected ?? priorOperation
      const requestID = request.headers.get("X-Client-Request-Id")
      if (requestID !== null && !validRequestID(requestID)) return json(400, { error: "Invalid request identity" })
      let body
      try { body = JSON.parse(await readBounded(request.body, signal, 2 * 1024 * 1024)) }
      catch (error) { return json(error instanceof RangeError ? 413 : 400, { error: "Invalid journal request" }) }
      if (!validResponseRequest(body, operation)) return json(400, { error: "Invalid journal request" })
      if (providerEnabled !== true) return json(503, { code: "openai_disabled", accessVerified: true })
      if (typeof rpc !== "function") return json(503, { error: "Journal request coordination unavailable" })
      token = await rpc("acquire_journal_ai_request", identity(), signal)
      if (!token) return json(429, { error: "Journal request busy or held" })
      const ready = await checkTalkAccess(base, headers, signal, fetcher)
      if (!sameTalkAccess(ready.grant, access.grant) || await rpc("journal_ai_request_current", { ...identity(), p_token: token }, signal) !== true) return json(403, { error: "Journal account changed" })
      signal.throwIfAborted()
      const result = await fetcher("https://api.openai.com/v1/responses", {
        method: "POST", redirect: "error", signal,
        headers: { ...openAIHeaders(openAIKey), "Content-Type": "application/json", ...(requestID ? { "X-Client-Request-Id": requestID } : {}) }, body: JSON.stringify(body),
      })
      if (!result.ok) { await result.body?.cancel(); return json(result.status === 429 ? 429 : 502, { error: "Journal AI unavailable" }) }
      const data = await readBounded(result.body, signal, 4 * 1024 * 1024)
      const current = await checkTalkAccess(base, headers, signal, fetcher)
      if (!sameTalkAccess(current.grant, access.grant) || await rpc("journal_ai_request_current", { ...identity(), p_token: token }, signal) !== true) return json(403, { error: "Journal permission changed" })
      signal.throwIfAborted()
      return json(200, JSON.parse(data))
    } catch { return json(signal.aborted ? 504 : 502, { error: "Journal AI unavailable" }) }
    finally {
      if (token) try { await rpc("release_journal_ai_request", { p_owner: grant.owner, p_token: token }, AbortSignal.timeout(5000)) } catch { /* Expiry retains coordination after a lost release. */ }
    }
  }
}
