import { instructions } from "./instructions.mjs"
import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, uuidPattern, validBearer } from "../_shared/talk-access.mjs"

const limit = 2 * 1024 * 1024
const names = ["wakeUp", "studyHours", "workHours", "didRight", "learned", "forTomorrow", "journal", "didWrong", "bedtime"]
const format = {
  type: "json_schema", name: "full_session_journal", strict: true,
  schema: {
    type: "object", additionalProperties: false, required: [...names, "rating"],
    properties: { ...Object.fromEntries(names.map(name => [name, { type: "string" }])), rating: { type: ["number", "null"] } },
  },
}

export function createHandler({ supabaseURL, publishableKey, openAIKey, providerEnabled = false, testAttemptID, permit, fetcher = fetch }) {
  const base = new URL(supabaseURL)
  if (!publishableKey || (providerEnabled === true && (!openAIKey || !testAttemptID || !permit))) throw Error("Talk organizer configuration is unavailable")
  return async request => {
    if (request.method !== "POST") return json(405, { error: "Use POST" })
    const authorization = request.headers.get("Authorization")
    if (!validBearer(authorization)) return json(401, { error: "Sign in to organize a Talk" })
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(120_000)])
    const auth = { Authorization: authorization, apikey: publishableKey }
    try {
      const access = await checkTalkAccess(base, auth, signal, fetcher)
      if (!access.grant) return json(access.status, { error: "Talk access unavailable" })

      let input
      try { input = JSON.parse(await readBounded(request.body, signal, 32_768)) }
      catch { return json(400, { error: "Invalid Talk request" }) }
      if (typeof input?.sessionID !== "string" || !uuidPattern.test(input.sessionID) ||
          !Number.isSafeInteger(input.revision) || input.revision < 1 ||
          Object.keys(input).length !== 2) {
        return json(400, { error: "Invalid Talk request" })
      }

      const sourceURL = new URL("/rest/v1/session_conversations", base)
      sourceURL.search = new URLSearchParams({
        select: "payload", user_id: "eq." + access.grant.owner,
        record_key: "eq." + input.sessionID.toLowerCase(), revision: "eq." + input.revision,
      })
      const source = await fetcher(sourceURL, { headers: auth, redirect: "error", signal })
      if (!source.ok) return json(503, { error: "Talk transcript unavailable" })
      const rows = JSON.parse(await readBounded(source.body, signal, limit))
      const transcript = Array.isArray(rows) && rows.length === 1 ? rows[0]?.payload : null
      if (transcript?.schemaVersion !== 4 || typeof transcript.conversationID !== "string" || transcript.conversationID.toLowerCase() !== input.sessionID.toLowerCase() ||
          transcript.revision !== input.revision || !["ended", "interrupted"].includes(transcript.state) ||
          transcript.endedAt == null || typeof transcript.transcript !== "string" || !transcript.transcript.trim()) {
        return json(409, { error: "Confirmed Talk transcript not available" })
      }
      const ready = await checkTalkAccess(base, auth, signal, fetcher)
      if (ready.grant?.sessionID !== access.grant.sessionID || ready.grant?.owner !== access.grant.owner) {
        return json(403, { error: "Talk access changed" })
      }
      signal.throwIfAborted()
      const testRequest = testAttemptID && permit && request.headers.get("X-Xjournal-Talk-Test") === testAttemptID
      if (!testRequest) return json(503, { code: "openai_disabled", accessVerified: true, transcriptRevision: transcript.revision })
      if (!await permit("organize", ready.grant, input.sessionID, signal)) return json(409, { error: "Talk organization permit unavailable" })
      signal.throwIfAborted()
      if (providerEnabled !== true) return json(503, {
        code: "openai_disabled", accessVerified: true, transcriptRevision: transcript.revision, permitClaimed: true,
      })
      const result = await fetcher("https://api.openai.com/v1/responses", {
        method: "POST", redirect: "error", signal,
        headers: { Authorization: "Bearer " + openAIKey, "Content-Type": "application/json" },
        body: JSON.stringify({
          model: "gpt-6-luna", store: false, max_output_tokens: 4096, instructions,
          input: transcript.transcript, text: { format },
        }),
      })
      if (!result.ok) {
        await result.body?.cancel()
        return json(result.status === 429 ? 429 : 502, { error: "Talk organization unavailable" })
      }
      const body = await readBounded(result.body, signal, limit)
      const current = await checkTalkAccess(base, auth, signal, fetcher)
      if (current.grant?.sessionID !== access.grant.sessionID || current.grant?.owner !== access.grant.owner) {
        return json(403, { error: "Talk access changed" })
      }
      return json(200, JSON.parse(body))
    } catch {
      return json(signal.aborted ? 504 : 502, { error: "Talk organization unavailable" })
    }
  }
}
