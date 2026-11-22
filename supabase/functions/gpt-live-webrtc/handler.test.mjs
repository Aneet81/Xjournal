import test from "node:test"
import assert from "node:assert/strict"
import { createHandler } from "./handler.mjs"

const sdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
const bearer = "Bearer test.account.signature"
const owner = "00000000-0000-0000-0000-000000000001"
const active = () => ({ owner, sessionID: "00000000-0000-0000-0000-000000000002", expiresAt: Date.now() + 60000 })
const key = "test-server-only-key"

function setup({ providerEnabled = true, openAIKey = key, userStatus = 200, approved = true, grant = active(), refreshedGrant = grant, providerStatus = 201, providerAnswer } = {}) {
  const calls = []
  const logged = []
  let checks = 0
  const handler = createHandler({
    supabaseURL: "https://example.supabase.co",
    publishableKey: "test-anon",
    providerEnabled: providerEnabled ?? undefined,
    openAIKey,
    logParameter: name => logged.push(name),
    async fetcher(url, options) {
      url = String(url)
      calls.push({ url, options })
      if (url.endsWith("/auth/v1/user")) {
        return Response.json({ id: owner, email_confirmed_at: "2026-11-21" }, { status: userStatus })
      }
      if (url.endsWith("/rpc/is_journal_owner")) return Response.json(approved)
      if (url.endsWith("/rpc/journal_gateway_access")) return Response.json(++checks === 1 ? grant : refreshedGrant)
      assert.equal(url, "https://api.openai.com/v1/live/sessions")
      return Response.json(providerAnswer ?? {
        session: { id: "live_test", unexpected: key },
        transport: { type: "webrtc", sdp, unexpected: key },
      }, { status: providerStatus })
    },
  })
  const request = (authorization = bearer, offer = sdp, contentType = "application/sdp") => handler(new Request("http://localhost/call", {
    method: "POST",
    headers: { ...(authorization ? { Authorization: authorization } : {}), "Content-Type": contentType },
    body: offer,
  }))
  return { request, calls, logged }
}

test("signed-out and malformed requests never reach upstream", async () => {
  const { request, calls } = setup()
  assert.equal((await request(null)).status, 401)
  assert.equal((await request("Bearer fake")).status, 401)
  assert.equal(calls.length, 0)
})

test("invalid or expired token stops at Supabase Auth", async () => {
  const { request, calls } = setup({ userStatus: 401 })
  assert.equal((await request()).status, 401)
  assert.equal(calls.length, 1)
})

test("signed-in but unapproved accounts never reach OpenAI", async () => {
  for (const approved of [false, { approved: true }]) {
    const { request, calls } = setup({ approved })
    assert.equal((await request()).status, 403)
    assert.equal(calls.length, 2)
    assert.equal(calls[1].options.headers.Authorization, bearer)
  }
})

test("approved account negotiates GPT-Live using the server key and fixed voice", async () => {
  const { request, calls } = setup()
  const response = await request()
  assert.equal(response.status, 201)
  assert.equal(response.headers.get("Cache-Control"), "no-store")
  assert.deepEqual(await response.json(), { session: { id: "live_test" }, transport: { type: "webrtc", sdp } })
  assert.equal(calls.length, 7)
  assert.equal(calls[0].options.headers.Authorization, bearer)
  assert.equal(calls[1].options.headers.Authorization, bearer)
  assert.equal(calls.at(-1).options.headers.Authorization, `Bearer ${key}`)
  assert.equal(calls.at(-1).options.method, "POST")
  assert.equal(calls.at(-1).options.headers["Content-Type"], "application/json")
  assert.deepEqual(JSON.parse(calls.at(-1).options.body), {
    session: {
      model: "gpt-live-1",
      store: false,
      audio: { output: { voice: "meridian" } },
      instructions: "Have a short, natural voice conversation. This is a private connectivity test.",
      client: {
        data_channel: {
          allowed_client_events: ["session.close"],
          allowed_server_events: [
            { type: "session.started" },
            { type: "session.input_transcript.delta" },
            { type: "session.output_transcript.delta" },
            { type: "session.closed" },
          ],
        },
      },
    },
    transport: { type: "webrtc", sdp },
  })
})

test("rejects malformed and oversized offers before OpenAI", async () => {
  const { request, calls } = setup()
  assert.equal((await request(bearer, "not SDP")).status, 400)
  assert.equal((await request(bearer, sdp + "a".repeat(65536))).status, 413)
  assert.equal(calls.length, 6)
})

test("hides upstream errors and rejects malformed answers", async () => {
  for (const options of [{ providerStatus: 429 }, { providerAnswer: { error: key } }]) {
    const { request } = setup(options)
    const response = await request()
    assert.equal(response.status, 502)
    assert.doesNotMatch(await response.text(), new RegExp(key))
  }
})

test("provider 400 logs only an allowlisted parameter and returns a generic error", async () => {
  const safe = "session.client.data_channel.allowed_server_events[0]"
  for (const param of [safe, undefined, key, sdp, safe + "\nprivate text"]) {
    const { request, logged } = setup({
      providerStatus: 400,
      providerAnswer: { error: { code: "unknown_parameter", param, message: key } },
    })
    const response = await request()
    assert.equal(response.status, 502)
    assert.deepEqual(await response.json(), { error: "Voice session setup failed" })
    assert.deepEqual(logged, param === safe ? [safe] : [])
  }
})

test("cancelling a stalled offer never dispatches to OpenAI", async () => {
  let checks = 0
  let beginRead
  const started = new Promise(resolve => { beginRead = resolve })
  let cancelled = false
  const body = new ReadableStream({
    pull() { beginRead() },
    cancel() { cancelled = true },
  }, { highWaterMark: 0 })
  const handle = createHandler({
    supabaseURL: "https://example.supabase.co",
    publishableKey: "test-anon",
    providerEnabled: true,
    openAIKey: key,
    fetcher: async () => ++checks === 1
      ? Response.json({ id: owner, email_confirmed_at: "2026-11-21" })
      : Response.json(checks === 2 ? true : active()),
  })
  const abort = new AbortController()
  const pending = handle(new Request("http://localhost/call", {
    method: "POST", duplex: "half", body, signal: abort.signal,
    headers: { Authorization: bearer, "Content-Type": "application/sdp" },
  }))
  await started
  abort.abort()
  assert.equal((await pending).status, 400)
  assert.equal(checks, 3)
  assert.equal(cancelled, true)
})


test("native setup permits journal recall and captions with fixed Meridian settings", async () => {
  const { request, calls } = setup()
  const input = [{ role: "developer", content: [{ type: "input_text", text: "Synthetic opening context." }] }]
  const response = await request(bearer, JSON.stringify({
    sdp, instructions: "Use synthetic journal context.", input, model: "ignored", voice: "ignored",
  }), "application/json")
  assert.equal(response.status, 201)
  const body = JSON.parse(calls.at(-1).options.body)
  assert.deepEqual(body.session.input, input)
  assert.equal(body.session.instructions, "Use synthetic journal context.")
  assert.equal(body.session.model, "gpt-live-1")
  assert.equal(body.session.audio.output.voice, "meridian")
  assert.equal(body.session.store, false)
  assert.equal(body.session.delegation.type, "client")
  assert.ok(body.session.client.data_channel.allowed_client_events.includes("session.commentary.append"))
  assert.ok(body.session.client.data_channel.allowed_server_events.some(event => event.type === "session.delegation.created"))
})

test("invalid native context never reaches OpenAI", async () => {
  const { request, calls } = setup()
  assert.equal((await request(bearer, JSON.stringify({ sdp, instructions: [] }), "application/json")).status, 400)
  assert.equal(calls.length, 3)
})


test("approved user needs a valid active matching grant before provider dispatch", async () => {
  for (const grant of [null, { ...active(), expiresAt: 1 }, { ...active(), owner: active().sessionID }]) {
    const { request, calls } = setup({ grant })
    assert.equal((await request()).status, 403)
    assert.equal(calls.length, 3)
  }
})


test("session revoked after initial offer admission cannot start OpenAI", async () => {
  const { request, calls } = setup({ refreshedGrant: null })
  assert.equal((await request()).status, 403)
  assert.equal(calls.length, 6)
  assert.ok(calls.every(call => call.url.startsWith("https://example.supabase.co/")))
})


test("default-off setup verifies session and offer without contacting OpenAI", async () => {
  for (const options of [{ providerEnabled: null }, { providerEnabled: false, openAIKey: "" }, { providerEnabled: "1" }]) {
    const { request, calls } = setup(options)
    const response = await request()
    assert.equal(response.status, 503)
    assert.deepEqual(await response.json(), { code: "openai_disabled", accessVerified: true })
    assert.equal(calls.length, 6)
    assert.ok(calls.every(call => call.url.startsWith("https://example.supabase.co/")))
  }
})

test("disabled setup still denies an unapproved or expired session", async () => {
  for (const options of [{ approved: false }, { grant: { ...active(), expiresAt: 1 } }]) {
    const { request, calls } = setup({ ...options, providerEnabled: false })
    assert.equal((await request()).status, 403)
    assert.ok(calls.every(call => call.url.startsWith("https://example.supabase.co/")))
  }
})
