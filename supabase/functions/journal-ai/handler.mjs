import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, sameTalkAccess, validBearer } from "../_shared/talk-access.mjs"
import { validResponseRequest } from "../_shared/ai-request.mjs"

// Typed organization, evidence selection and explicit journal refresh all use the
// same authenticated server transport. Never accept a destination or provider key.
export function createHandler({ supabaseURL, publishableKey, openAIKey,
  providerEnabled = false, fetcher = fetch }) {
  const base = new URL(supabaseURL)
  if (!publishableKey || (providerEnabled === true && !openAIKey)) throw Error("Journal AI configuration unavailable")
  return async request => {
    if (request.method !== "POST") return json(405, { error: "Use POST" })
    const authorization = request.headers.get("Authorization")
    if (!validBearer(authorization)) return json(401, { error: "Sign in to use journal AI" })
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(300_000)])
    const headers = { Authorization: authorization, apikey: publishableKey }
    try {
      const access = await checkTalkAccess(base, headers, signal, fetcher)
      if (!access.grant) return json(access.status, { error: "Journal AI unavailable" })
      const operation = request.headers.get("X-Journal-Operation")
      let body
      try { body = JSON.parse(await readBounded(request.body, signal, 2 * 1024 * 1024)) }
      catch (error) { return json(error instanceof RangeError ? 413 : 400, { error: "Invalid journal request" }) }
      if (!validResponseRequest(body, operation)) return json(400, { error: "Invalid journal request" })
      if (providerEnabled !== true) return json(503, { code: "openai_disabled", accessVerified: true })
      const ready = await checkTalkAccess(base, headers, signal, fetcher)
      if (!sameTalkAccess(ready.grant, access.grant)) return json(403, { error: "Journal account changed" })
      signal.throwIfAborted()
      const result = await fetcher("https://api.openai.com/v1/responses", {
        method: "POST", redirect: "error", signal,
        headers: { Authorization: "Bearer " + openAIKey, "Content-Type": "application/json" }, body: JSON.stringify(body),
      })
      if (!result.ok) { await result.body?.cancel(); return json(result.status === 429 ? 429 : 502, { error: "Journal AI unavailable" }) }
      const data = await readBounded(result.body, signal, 4 * 1024 * 1024)
      const current = await checkTalkAccess(base, headers, signal, fetcher)
      if (!sameTalkAccess(current.grant, access.grant)) return json(403, { error: "Journal permission changed" })
      return json(200, JSON.parse(data))
    } catch { return json(signal.aborted ? 504 : 502, { error: "Journal AI unavailable" }) }
  }
}
