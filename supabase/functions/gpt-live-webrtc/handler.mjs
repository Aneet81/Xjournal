const limit = 64 * 1024
const maximumRequestTime = 25_000
const openaiSessionURL = "https://api.openai.com/v1/live/sessions"

function json(status, body) {
  return Response.json(body, {
    status,
    headers: { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" },
  })
}

async function readBounded(stream, signal) {
  if (!stream) return ""
  const reader = stream.getReader()
  const decoder = new TextDecoder("utf-8", { fatal: true })
  let bytes = 0
  let text = ""
  const cancel = () => { void reader.cancel().catch(() => {}) }
  signal.addEventListener("abort", cancel, { once: true })
  try {
    signal.throwIfAborted()
    while (true) {
      const { value, done } = await reader.read()
      signal.throwIfAborted()
      if (done) return text + decoder.decode()
      bytes += value.byteLength
      if (bytes > limit) throw new RangeError("Body too large")
      text += decoder.decode(value, { stream: true })
    }
  } catch (error) {
    cancel()
    throw error
  } finally {
    signal.removeEventListener("abort", cancel)
    reader.releaseLock()
  }
}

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

export function createHandler({ supabaseURL, publishableKey, openAIKey, fetcher = fetch, logParameter = console.warn }) {
  const base = new URL(supabaseURL)
  const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(base.hostname)
  // The managed Edge runtime can address its own gateway by this internal Docker name.
  const localGateway = base.hostname === "kong"
  if (!(base.protocol === "https:" || (base.protocol === "http:" && (loopback || localGateway))) ||
      base.username || base.password || base.search || base.hash || base.pathname !== "/" ||
      !publishableKey || !openAIKey) {
    throw new Error("Invalid GPT-Live prototype server configuration")
  }
  return async function handle(request) {
    if (request.method !== "POST") return json(405, { error: "Use POST" })
    const authorization = request.headers.get("Authorization")
    if (!authorization || authorization.length > 16384 ||
        !/^Bearer [\w-]+\.[\w-]+\.[\w-]+$/.test(authorization)) {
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
      const userResponse = await fetcher(new URL("/auth/v1/user", base), {
        headers: auth, signal, redirect: "error",
      })
      if (userResponse.status === 401 || userResponse.status === 403) {
        return json(401, { error: "Sign in to start a call" })
      }
      if (!userResponse.ok) return json(503, { error: "Unable to verify sign-in" })
      const user = await userResponse.json()
      if (typeof user?.id !== "string" || !user.email_confirmed_at) {
        return json(403, { error: "This account cannot start calls" })
      }
      const approval = await fetcher(new URL("/rest/v1/rpc/is_journal_owner", base), {
        method: "POST", headers: { ...auth, "Content-Type": "application/json" },
        body: "{}", signal, redirect: "error",
      })
      if (approval.status === 401 || approval.status === 403) {
        return json(403, { error: "This account cannot start calls" })
      }
      if (!approval.ok) return json(503, { error: "Unable to verify approval" })
      if (await approval.json() !== true) {
        return json(403, { error: "This account cannot start calls" })
      }

      let offer, journalContext
      try {
        const body = await readBounded(request.body, signal)
        if (native) {
          const value = JSON.parse(body)
          const text = value?.input?.[0]?.content?.[0]?.text
          if (typeof value?.instructions !== "string" || new TextEncoder().encode(value.instructions).length > 16_000 ||
              typeof text !== "string" || new TextEncoder().encode(text).length > 8_192) {
            return json(400, { error: "Invalid journal voice context" })
          }
          offer = value.sdp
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
      signal.throwIfAborted()
      const result = await fetcher(openaiSessionURL, {
        method: "POST", redirect: "error", signal,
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
          const payload = JSON.parse(await readBounded(result.body, signal))
          const parameter = payload?.error?.param
          if (safeParameterNames.has(parameter)) logParameter(parameter)
        }
        return json(502, { error: "Voice session setup failed" })
      }
      const answer = JSON.parse(await readBounded(result.body, signal))
      if (typeof answer?.session?.id !== "string" || !answer.session.id ||
          answer?.transport?.type !== "webrtc" || !validSDP(answer.transport.sdp)) {
        return json(502, { error: "Invalid voice session answer" })
      }
      return json(201, { session: { id: answer.session.id }, transport: { type: "webrtc", sdp: answer.transport.sdp } })
    } catch {
      return json(502, { error: "Voice session setup failed" })
    }
  }
}
