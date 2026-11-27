import { talkLimitMS } from "../_shared/talk-cutoff.mjs"
import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, uuidPattern, validBearer } from "../_shared/talk-access.mjs"

const limit = 64 * 1024
const maximumRequestTime = 25_000
const openaiSessionURL = "https://api.openai.com/v1/live/sessions"

function validSDP(sdp) {
  return typeof sdp === "string" && /^v=0\r?\n/.test(sdp) &&
    /^m=audio [1-9]\d* /m.test(sdp) && !sdp.includes("\0")
}

// Only log known request paths, never arbitrary provider text or field values.
const safeParameterNames = new Set([
  "session", "session.type", "session.model", "session.store", "session.instructions",
  "session.audio", "session.audio.output", "session.audio.output.voice",
  "session.client", "session.client.data_channel",
  "session.client.data_channel.allowed_client_events",
  "session.client.data_channel.allowed_server_events",
  "session.client.data_channel.allowed_server_events[0]",
  "session.client.data_channel.allowed_server_events[1]",
  "session.client.data_channel.allowed_server_events[0].type",
  "session.client.data_channel.allowed_server_events[1].type",
  "session.client.data_channel.allowed_server_events[2]",
  "session.client.data_channel.allowed_server_events[3]",
  "session.client.data_channel.allowed_server_events[2].type",
  "session.client.data_channel.allowed_server_events[3].type",
  "transport", "transport.type", "transport.sdp",
])

export function createHandler({ supabaseURL, publishableKey, openAIKey, providerEnabled = false, testAttemptID, permit, armClose, dailyOwner, dailyQuota, ownerClaim, closeUnarmed, wallNow = Date.now, retainSetup, now = () => performance.now(), fetcher = fetch, logParameter = console.warn }) {
  const ownerOnly = dailyOwner !== undefined
  const daily = ownerOnly && dailyQuota !== undefined
  if (ownerOnly && (!uuidPattern.test(dailyOwner) || (!daily && !ownerClaim) ||
      (daily && ownerClaim) || (providerEnabled && !closeUnarmed) || testAttemptID || permit || armClose)) {
    throw Error("Invalid daily Talk configuration")
  }
  const base = new URL(supabaseURL)
  const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(base.hostname)
  // The managed Edge runtime can address its own gateway by this internal Docker name.
  const localGateway = base.hostname === "kong"
  if (!(base.protocol === "https:" || (base.protocol === "http:" && (loopback || localGateway))) ||
      base.username || base.password || base.search || base.hash || base.pathname !== "/" ||
      !publishableKey || (providerEnabled === true && (!openAIKey || (!ownerOnly && (!testAttemptID || !permit || !armClose))))) {
    throw new Error("Invalid GPT-Live prototype server configuration")
  }
  return async function handle(request) {
    if (request.method !== "POST") return json(405, { error: "Use POST" })
    const authorization = request.headers.get("Authorization")
    if (!validBearer(authorization)) {
      return json(401, { error: "Sign in to start a call" })
    }
    const contentType = request.headers.get("Content-Type")?.split(";")[0].trim()
    const native = contentType === "application/json"
    if (!native && contentType !== "application/sdp") {
      return json(415, { error: "Send an SDP offer" })
    }
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(maximumRequestTime)])
    const auth = { Authorization: authorization, apikey: publishableKey }
    try {
      const access = await checkTalkAccess(base, auth, signal, fetcher)
      if (!access.grant) return json(access.status, { error: "This session cannot start calls" })

      if (ownerOnly && access.grant.owner !== dailyOwner.toLowerCase()) return json(403, { error: "Talk access unavailable" })

      let offer, journalContext, talkID
      try {
        const body = await readBounded(request.body, signal, limit)
        if (native) {
          const value = JSON.parse(body)
          const text = value?.input?.[0]?.content?.[0]?.text
          if (typeof value?.instructions !== "string" || new TextEncoder().encode(value.instructions).length > 16_000 ||
              typeof text !== "string" || new TextEncoder().encode(text).length > 8_192) {
            return json(400, { error: "Invalid journal voice context" })
          }
          offer = value.sdp
          talkID = value.talkID
          journalContext = {
            instructions: value.instructions,
            input: [{ role: "developer", content: [{ type: "input_text", text }] }],
            delegation: { type: "client", acknowledgement_delay_ms: 800 },
          }
        } else {
          offer = body
        }
      } catch (error) {
        return json(error instanceof RangeError ? 413 : 400, { error: "Invalid SDP offer" })
      }
      if (!validSDP(offer)) return json(400, { error: "Invalid SDP offer" })
      const ready = await checkTalkAccess(base, auth, signal, fetcher)
      if (ready.grant?.sessionID !== access.grant.sessionID || ready.grant?.owner !== access.grant.owner) {
        return json(403, { error: "Talk access changed" })
      }
      signal.throwIfAborted()
      const testRequest = testAttemptID && permit && request.headers.get("X-Xjournal-Talk-Test") === testAttemptID
      if (!ownerOnly && !testRequest) return json(503, { code: "openai_disabled", accessVerified: true })
      if (typeof talkID !== "string" || !uuidPattern.test(talkID)) return json(400, { error: "Talk ID required" })
      if (!ownerOnly && !await permit("setup", ready.grant, talkID, signal)) return json(409, { error: "Talk setup permit unavailable" })
      signal.throwIfAborted()
      if (daily) {
        const cutoffReady = await dailyQuota.isReady(AbortSignal.any([signal, AbortSignal.timeout(2500)]))
        if (providerEnabled !== true) return json(503, { code: "openai_disabled", accessVerified: true, cutoffReady })
        if (!cutoffReady) return json(503, { code: "cutoff_unavailable" })
      }
      if (providerEnabled !== true) {
        if (!ownerOnly && !await permit("ready", ready.grant, talkID, signal)) return json(409, { error: "Talk setup permit unavailable" })
        return json(503, { code: "openai_disabled", accessVerified: true, ...(!ownerOnly && { permitClaimed: true }) })
      }
      if (ownerOnly && !daily) {
        if (!await ownerClaim(ready.grant.owner, talkID, signal)) return json(409, { error: "Talk already started" })
        const current = await checkTalkAccess(base, auth, signal, fetcher)
        if (current.grant?.owner !== ready.grant.owner || current.grant?.sessionID !== ready.grant.sessionID) {
          return json(403, { error: "Talk access changed" })
        }
        signal.throwIfAborted()
      }
      const reservation = daily ? await dailyQuota.reserve(ready.grant.owner, signal, talkID) : null
      if (daily) {
        if (!reservation) return json(429, { error: "Daily Talk allowance unavailable" })
        let dispatchAllowed = false
        try {
          const current = await checkTalkAccess(base, auth, signal, fetcher)
          if (current.grant?.owner !== ready.grant.owner || current.grant?.sessionID !== ready.grant.sessionID) {
            return json(403, { error: "Talk access changed" })
          }
          signal.throwIfAborted()
          if (reservation.deadline - wallNow() <= maximumRequestTime + 5000) {
            return json(429, { error: "Daily Talk allowance unavailable" })
          }
          dispatchAllowed = true
        } finally {
          if (!dispatchAllowed) await dailyQuota.settle(reservation.id, 0, AbortSignal.timeout(5000))
        }
      }
      const deadline = now() + talkLimitMS
      // Keep reading the provider reply after a client disconnect so a known session can still be closed.
      const providerSignal = AbortSignal.timeout(maximumRequestTime)
      const pending = (async () => {
        const result = await fetcher(openaiSessionURL, {
          method: "POST", redirect: "error", signal: providerSignal,
          headers: { Authorization: `Bearer ${openAIKey}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            transport: { type: "webrtc", sdp: offer },
            session: {
              model: "gpt-live-1", store: false,
              audio: { output: { voice: "meridian" } },
              instructions: "Have a short, natural voice conversation. This is a private connectivity test.",
              ...journalContext,
              client: {
                data_channel: {
                  allowed_client_events: native
                    ? ["session.close", "session.commentary.append", "session.thinking.append", "session.instructions.append"]
                    : ["session.close"],
                  allowed_server_events: [
                    { type: "session.started" },
                    { type: "session.input_transcript.delta" },
                    { type: "session.output_transcript.delta" },
                    { type: "session.closed" },
                    ...(native ? ["session.delegation.created", "session.commentary.appended", "session.thinking.appended",
                      "session.instructions.appended", "session.usage.updated", "error"].map(type => ({ type })) : []),
                  ],
                },
              },
            },
          }),
        })
        if (result.status !== 201) {
          if (result.status === 400) {
            const payload = JSON.parse(await readBounded(result.body, providerSignal, limit))
            const parameter = payload?.error?.param
            if (safeParameterNames.has(parameter)) logParameter(parameter)
          }
          return json(502, { error: "Voice session setup failed" })
        }
        const answer = JSON.parse(await readBounded(result.body, providerSignal, limit))
        if (typeof answer?.session?.id !== "string" || !/^[A-Za-z0-9_-]{1,256}$/.test(answer.session.id)) {
          return json(502, { error: "Invalid voice session answer" })
        }
        if (daily) {
          try {
            await dailyQuota.supervise(answer.session.id, reservation, AbortSignal.timeout(5000))
          } catch {
            await closeUnarmed(answer.session.id)
            return json(502, { error: "Voice cutoff registration failed" })
          }
        }
        else if (!ownerOnly) await armClose(answer.session.id, deadline)
        if (ownerOnly && !daily && (signal.aborted || answer?.transport?.type !== "webrtc" || !validSDP(answer.transport.sdp))) {
          await closeUnarmed(answer.session.id)
          return json(502, { error: "Invalid voice session answer" })
        }
        signal.throwIfAborted()
        if (answer?.transport?.type !== "webrtc" || !validSDP(answer.transport.sdp) ||
            (daily ? wallNow() >= reservation.deadline :
              !ownerOnly && (now() >= deadline || !await permit("ready", ready.grant, talkID, signal) || now() >= deadline))) {
          return json(502, { error: "Invalid voice session answer" })
        }
        return json(201, { session: { id: answer.session.id }, transport: { type: "webrtc", sdp: answer.transport.sdp } })
      })()
      retainSetup?.(pending.then(() => {}, () => {}))
      return await pending
    } catch {
      return json(502, { error: "Voice session setup failed" })
    }
  }
}
