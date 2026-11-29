import { openAIHeaders } from "../_shared/openai-project.mjs"
import { instructions } from "./instructions.mjs"
import { createOrganizationAdmission } from "./admission.mjs"
import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, sameTalkAccess, uuidPattern, validBearer } from "../_shared/talk-access.mjs"

const limit = 2 * 1024 * 1024
const names = ["wakeUp", "studyHours", "workHours", "didRight", "learned", "forTomorrow", "journal", "didWrong", "bedtime"]
const format = {
  type: "json_schema", name: "full_session_journal", strict: true,
  schema: {
    type: "object", additionalProperties: false, required: [...names, "rating"],
    properties: { ...Object.fromEntries(names.map(name => [name, { type: "string" }])), rating: { type: ["number", "null"] } },
  },
}

// Keep the existing iPhone response contract without caching provider metadata or source text.
function completedResult(body) {
  if (body?.status !== "completed" || !Array.isArray(body.output) ||
      typeof body.id !== "string" || !body.id || new TextEncoder().encode(body.id).length > 256) return null
  const content = body.output.flatMap(item => Array.isArray(item?.content) ? item.content : [])
  if (content.some(item => item?.type === "refusal")) return null
  const texts = content.filter(item => item?.type === "output_text" && typeof item.text === "string")
  if (texts.length !== 1) return null
  const fields = JSON.parse(texts[0].text)
  if (!fields || Object.keys(fields).length !== names.length + 1 ||
      !names.every(name => typeof fields[name] === "string") ||
      !(fields.rating === null || Number.isFinite(fields.rating))) return null
  const usage = Object.fromEntries(["input_tokens", "output_tokens", "total_tokens"]
    .filter(name => Number.isSafeInteger(body.usage?.[name]) && body.usage[name] >= 0)
    .map(name => [name, body.usage[name]]))
  return { id: body.id, status: "completed", usage, output: [{ content: [{ type: "output_text", text: JSON.stringify(fields) }] }] }
}

export function createHandler(options) {
  const { supabaseURL, publishableKey, openAIKey, providerEnabled = false, fetcher = fetch } = options
  const admission = createOrganizationAdmission(options)
  const base = new URL(supabaseURL)
  if (!publishableKey || (providerEnabled === true && !openAIKey)) throw Error("Talk organizer configuration is unavailable")
  return async request => {
    if (request.method !== "POST") return json(405, { error: "Use POST" })
    const authorization = request.headers.get("Authorization")
    if (!validBearer(authorization)) return json(401, { error: "Sign in to organize a Talk" })
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(300_000)])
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
      if (!sameTalkAccess(ready.grant, access.grant)) {
        return json(403, { error: "Talk access changed" })
      }
      signal.throwIfAborted()
      const stillApproved = async () => {
        const current = await checkTalkAccess(base, auth, signal, fetcher)
        return sameTalkAccess(current.grant, access.grant)
      }
      const reservation = await admission.reserve({ request, grant: ready.grant, input, transcript, signal })
      if (reservation instanceof Response) return reservation
      if ("result" in reservation) {
        const saved = completedResult(reservation.result)
        if (!saved) return json(503, { error: "Talk result unavailable" })
        if (!await stillApproved()) return json(403, { error: "Talk access changed" })
        return json(200, saved)
      }
      if (reservation.recheck && !await stillApproved()) return json(403, { error: "Talk access changed" })
      signal.throwIfAborted()
      const result = await fetcher("https://api.openai.com/v1/responses", {
        method: "POST", redirect: "error", signal,
        headers: { ...openAIHeaders(openAIKey), "Content-Type": "application/json" },
        body: JSON.stringify({
          model: "gpt-6-luna", store: false, instructions, max_output_tokens: reservation.outputTokenCap,
          input: transcript.transcript, text: { format },
        }),
      })
      if (!result.ok) {
        await result.body?.cancel().catch(() => {})
        await reservation.failed().catch(() => {})
        return json(result.status === 429 ? 429 : 502, { error: "Talk organization unavailable" })
      }
      // A failed body transport is uncertain; only a fully received invalid response may retry.
      const body = await readBounded(result.body, signal, limit)
      let completed
      try { completed = completedResult(JSON.parse(body)) }
      catch { completed = null }
      if (!completed) {
        await reservation.failed().catch(() => {})
        return json(502, { error: "Talk organization did not complete" })
      }
      if (await reservation.save(completed) !== true) {
        return json(503, { error: "Talk result could not be saved" })
      }
      if (!await stillApproved()) return json(403, { error: "Talk access changed" })
      return json(200, completed)
    } catch {
      return json(signal.aborted ? 504 : 502, { error: "Talk organization unavailable" })
    }
  }
}
