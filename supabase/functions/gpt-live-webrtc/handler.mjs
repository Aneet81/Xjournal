import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, sameTalkAccess, uuidPattern, validBearer } from "../_shared/talk-access.mjs"

const limit = 64 * 1024
const maximumRequestTime = 25_000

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

export function createHandler({ supabaseURL, publishableKey, openAIKey, providerEnabled = false,
  claimSetup, closeUnarmed, retainSetup, createSession, fetcher = fetch, logParameter = console.warn }) {
  const base = new URL(supabaseURL)
  const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(base.hostname)
  // The managed Edge runtime can address its own gateway by this internal Docker name.
  const localGateway = base.hostname === "kong"
  if (!(base.protocol === "https:" || (base.protocol === "http:" && (loopback || localGateway))) ||
      base.username || base.password || base.search || base.hash || base.pathname !== "/" ||
      !publishableKey || (providerEnabled === true && (!openAIKey || !claimSetup || !closeUnarmed || typeof createSession !== "function"))) {
    throw new Error("Invalid GPT-Live server configuration")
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


      let offer, journalContext, talkID, responses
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
          responses=value.responses
          if(value.responsesPilot!==undefined||value.activation!==undefined||!responses||responses.version!==1||typeof responses.timeZone!=='string'||responses.timeZone.length>128||Object.keys(responses).some(k=>!['version','timeZone'].includes(k)))return json(426,{code:'app_update_required',error:'Update SELF TALK to use backend voice.'})
          try{new Intl.DateTimeFormat('en-CA',{timeZone:responses.timeZone}).format(new Date())}catch{return json(400,{error:'Invalid timezone'})}
          journalContext = {
            instructions: value.instructions,
            input: [{ role: "developer", content: [{ type: "input_text", text }] }],

          }
        } else {
          return json(426,{code:'app_update_required',error:'Update SELF TALK to use backend voice.'})
        }
      } catch (error) {
        return json(error instanceof RangeError ? 413 : 400, { error: "Invalid SDP offer" })
      }
      if (!validSDP(offer)) return json(400, { error: "Invalid SDP offer" })
      const ready = await checkTalkAccess(base, auth, signal, fetcher)
      if (!sameTalkAccess(ready.grant, access.grant)) {
        return json(403, { error: "Talk access changed" })
      }
      signal.throwIfAborted()
      if (typeof talkID !== "string" || !uuidPattern.test(talkID)) return json(400, { error: "Talk ID required" })
      if (providerEnabled !== true) return json(503, { code: "openai_disabled", accessVerified: true })
      const capabilities=await createSession({capabilities:true},signal)
      if(capabilities.status!==200)return json(503,{code:'voice_unavailable',error:'Backend voice is unavailable. No call was started.'})
      const capability=JSON.parse(await readBounded(capabilities.body,signal,4096))
      if(capability?.protocol!==1||capability?.responses!==true)return json(503,{code:'voice_unavailable',error:'Backend voice is disabled or needs updating. No call was started.'})
      if (!await claimSetup(ready.grant.owner, talkID, signal)) return json(409, { error: "Talk already started" })
      const current = await checkTalkAccess(base, auth, signal, fetcher)
      if (!sameTalkAccess(current.grant, ready.grant)) {
        return json(403, { error: "Talk access changed" })
      }
      signal.throwIfAborted()
      // Keep reading the provider reply after a client disconnect so a known session can still be closed.
      const providerSignal = AbortSignal.timeout(maximumRequestTime)
      const pending = (async () => {
        const result = await createSession({
          grant: ready.grant, talkID, clientLease: request.headers.get("X-Journal-Supervision") === "1",
          responses,
          payload: {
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
          },
        }, providerSignal)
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
        if(answer.responses?.version!==1||answer.responses?.type!=='responses'){
          await closeUnarmed(answer.session.id)
          return json(502,{error:'Responses voice confirmation unavailable'})
        }
        // A disconnected caller must not leave a newly created paid session running.
        if (signal.aborted || answer.supervised !== true || answer?.transport?.type !== "webrtc" || !validSDP(answer.transport.sdp)) {
          await closeUnarmed(answer.session.id)
          return json(502, { error: "Invalid voice session answer" })
        }
        const delivery = await checkTalkAccess(base, auth, signal, fetcher).catch(() => null)
        if (!sameTalkAccess(delivery?.grant, ready.grant) || signal.aborted) {
          await closeUnarmed(answer.session.id)
          return json(403, { error: "Talk access changed" })
        }
        return json(201, { session: { id: answer.session.id }, transport: { type: "webrtc", sdp: answer.transport.sdp }, responses:answer.responses, ...(request.headers.get("X-Journal-Supervision") === "1" ? { supervision: { talkID, intervalSeconds: 15 } } : {}) })
      })()
      retainSetup?.(pending.then(() => {}, () => {}))
      return await pending
    } catch {
      return json(502, { error: "Voice session setup failed" })
    }
  }
}
