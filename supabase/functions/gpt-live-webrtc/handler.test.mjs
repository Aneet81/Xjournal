import test from "node:test"
import assert from "node:assert/strict"
import { createHandler } from "./handler.mjs"

const sdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
const bearer = "Bearer test.account.signature"
const owner = "00000000-0000-0000-0000-000000000001"
const talkID = "00000000-0000-0000-0000-000000000003"
const active = () => ({ owner, sessionID: "00000000-0000-0000-0000-000000000002", expiresAt: Date.now() + 60000 })
const key = "test-server-only-key"

function setup({ providerEnabled = true, openAIKey = key, userStatus = 200, approved = true,
  grant = active(), refreshedGrant = grant, providerStatus = 201, providerAnswer,
  capabilitiesAnswer = {protocol:1,responses:true}, claimSetup = async () => true, closeUnarmed = async () => {}, retainSetup, onProvider, onSetup } = {}) {
  const calls = []
  const logged = []
  let checks = 0
  const config = {
    supabaseURL: "https://example.supabase.co",
    publishableKey: "test-anon",
    providerEnabled: providerEnabled ?? undefined, claimSetup, closeUnarmed, retainSetup,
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
      if (new URL(url).pathname.endsWith("/hwmt_backend_settings")) return Response.json([{ ai_consent_version: 1, ai_consent_id: "77777777-7777-4777-8777-777777777777" }])
      assert.equal(url, "https://api.openai.com/v1/live/sessions")
      await onProvider?.(options)
      return Response.json(providerAnswer ?? {
        responses:{version:1,type:'responses'},supervised: true, session: { id: "live_test", unexpected: key },
        transport: { type: "webrtc", sdp, unexpected: key },
      }, { status: providerStatus })
    },
  }
  config.createSession = async (input,signal) => {if(input.capabilities===true)return Response.json(capabilitiesAnswer);onSetup?.(input);return config.fetcher("https://api.openai.com/v1/live/sessions", {
    method: "POST", redirect: "error", signal, headers: { Authorization: "Bearer " + openAIKey, "Content-Type": "application/json" }, body: JSON.stringify(input.payload),
  })}
  const handler = createHandler(config)
  const request = (authorization = bearer, offer = JSON.stringify({ responses:{version:1,timeZone:"UTC"}, sdp, talkID, instructions: "", input: [{ content: [{ text: "" }] }] }), contentType = "application/json", signal) => handler(new Request("http://localhost/call", {
    signal,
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

test('older apps, pilot markers and unsupported Responses requests fail before reservation or paid setup',async()=>{
 for(const responses of [undefined,{version:2,timeZone:'UTC'},{version:1,timeZone:'UTC',owner}]){
  let claims=0,paid=0;const f=setup({claimSetup:async()=>{claims++;return true},onSetup:()=>paid++})
  const r=await f.request(bearer,JSON.stringify({sdp,talkID,instructions:'',input:[{content:[{text:''}]}],responses}))
  assert.equal(r.status,426);assert.equal(claims,0);assert.equal(paid,0)
 }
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
  assert.deepEqual(await response.json(), { responses:{version:1,type:"responses"}, session: { id: "live_test" }, transport: { type: "webrtc", sdp } })
  assert.equal(calls.length, 17)
  assert.equal(calls[0].options.headers.Authorization, bearer)
  assert.equal(calls[1].options.headers.Authorization, bearer)
  assert.equal(calls.find(call => call.url.includes("api.openai.com")).options.headers.Authorization, `Bearer ${key}`)
  assert.equal(calls.find(call => call.url.includes("api.openai.com")).options.method, "POST")
  assert.equal(calls.find(call => call.url.includes("api.openai.com")).options.headers["Content-Type"], "application/json")
  assert.deepEqual(JSON.parse(calls.find(call => call.url.includes("api.openai.com")).options.body), {
    session: {
      model: "gpt-live-1",
      store: false,
      audio: { output: { voice: "meridian" } },
      instructions: "", input: [{ role: "developer", content: [{ type: "input_text", text: "" }] }],
      client: {
        data_channel: {
          allowed_client_events: ["session.close", "session.commentary.append", "session.thinking.append", "session.instructions.append"],
          allowed_server_events: [
            { type: "session.started" },
            { type: "session.input_transcript.delta" },
            { type: "session.output_transcript.delta" },
            { type: "session.closed" },
            ...["session.delegation.created", "session.commentary.appended", "session.thinking.appended",
              "session.instructions.appended", "session.usage.updated", "error"].map(type => ({ type })),
          ],
        },
      },
    },
    transport: { type: "webrtc", sdp },
  })
})

test("rejects malformed and oversized offers before OpenAI", async () => {
  const { request, calls } = setup()
  assert.equal((await request(bearer, "not SDP", "application/sdp")).status, 426)
  assert.equal((await request(bearer, sdp + "a".repeat(65536), "application/sdp")).status, 413)
  assert.equal(calls.length, 8)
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
    providerEnabled: true, claimSetup: async () => true, closeUnarmed: async () => {},
    openAIKey: key, createSession: async () => assert.fail("Unexpected paid setup"),
    fetcher: async url => {
      checks++
      if (String(url).endsWith("/hwmt_backend_settings?select=ai_consent_version%2Cai_consent_id&user_id=eq." + owner)) return Response.json([{ ai_consent_version: 1, ai_consent_id: "77777777-7777-4777-8777-777777777777" }])
      return checks === 1 ? Response.json({ id: owner, email_confirmed_at: "2026-11-21" }) : Response.json(checks === 2 ? true : active())
    },
  })
  const abort = new AbortController()
  const pending = handle(new Request("http://localhost/call", {
    method: "POST", duplex: "half", body, signal: abort.signal,
    headers: { Authorization: bearer, "Content-Type": "application/sdp" },
  }))
  await started
  abort.abort()
  assert.equal((await pending).status, 400)
  assert.equal(checks, 4)
  assert.equal(cancelled, true)
})


test("native setup permits journal recall and captions with fixed Meridian settings", async () => {
  const { request, calls } = setup()
  const input = [{ role: "developer", content: [{ type: "input_text", text: "Synthetic opening context." }] }]
  const response = await request(bearer, JSON.stringify({
    responses:{version:1,timeZone:"UTC"}, sdp, talkID, instructions: "Use synthetic journal context.", input, model: "ignored", voice: "ignored",
  }), "application/json")
  assert.equal(response.status, 201)
  const body = JSON.parse(calls.find(call => call.url.includes("api.openai.com")).options.body)
  assert.deepEqual(body.session.input, input)
  assert.equal(body.session.instructions, "Use synthetic journal context.")
  assert.equal(body.session.model, "gpt-live-1")
  assert.equal(body.session.audio.output.voice, "meridian")
  assert.equal(body.session.store, false)
  assert.equal(body.session.delegation, undefined) // Railway owns Responses configuration, never the phone.
  assert.ok(body.session.client.data_channel.allowed_client_events.includes("session.commentary.append"))
  assert.ok(body.session.client.data_channel.allowed_server_events.some(event => event.type === "session.delegation.created"))
})

test("invalid native context never reaches OpenAI", async () => {
  const { request, calls } = setup()
  assert.equal((await request(bearer, JSON.stringify({ responses:{version:1,timeZone:"UTC"}, sdp, talkID, instructions: [] }), "application/json")).status, 400)
  assert.equal(calls.length, 4)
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
  assert.equal(calls.length, 7)
  assert.ok(calls.every(call => call.url.startsWith("https://example.supabase.co/")))
})


test("default-off setup verifies session and offer without contacting OpenAI", async () => {
  for (const options of [{ providerEnabled: null }, { providerEnabled: false, openAIKey: "" }, { providerEnabled: "1" }]) {
    const { request, calls } = setup(options)
    const response = await request()
    assert.equal(response.status, 503)
    assert.deepEqual(await response.json(), { code: "openai_disabled", accessVerified: true })
    assert.equal(calls.length, 8)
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


test("all accounts use one setup path without a test marker or account-specific cap", async () => {
  for (const id of [owner, "11111111-1111-4111-8111-111111111111"]) {
    const original = active()
    const grant = { ...original, owner: id }
    let claims = 0
    const handler = createHandler({
      supabaseURL: "https://example.supabase.co", publishableKey: "synthetic", providerEnabled: true,
      openAIKey: key, claimSetup: async (account, talk) => { assert.equal(account, id); assert.equal(talk, talkID); return ++claims === 1 },
      closeUnarmed: async () => assert.fail("Valid session was closed"),
      createSession: async input => input.capabilities===true?Response.json({protocol:1,responses:true}):Response.json({responses:{version:1,type:'responses'},supervised:true,session:{id:"live_test"},transport:{type:"webrtc",sdp}},{status:201}),
      fetcher: async url => {
        const path = new URL(url).pathname
        if (path.endsWith("/user")) return Response.json({ id, email_confirmed_at: "yes" })
        if (path.endsWith("/is_journal_owner")) return Response.json(true)
        if (path.endsWith("/journal_gateway_access")) return Response.json(grant)
        if (path.endsWith("/hwmt_backend_settings")) return Response.json([{ ai_consent_version: 1, ai_consent_id: "77777777-7777-4777-8777-777777777777" }])
        return Response.json({ session: { id: "live_test" }, transport: { type: "webrtc", sdp } }, { status: 201 })
      },
    })
    const call = () => handler(new Request("https://example.invalid", { method: "POST", headers: { Authorization: bearer, "Content-Type": "application/json" }, body: JSON.stringify({ responses:{version:1,timeZone:"UTC"}, sdp, talkID, instructions: "", input: [{ content: [{ text: "" }] }] }) }))
    assert.equal((await call()).status, 201)
    assert.equal((await call()).status, 409)
  }
})

test("a disconnected caller closes a known provider session instead of leaking it", async () => {
  const abort = new AbortController()
  const closed = []
  const mock = setup({ onProvider: () => abort.abort(), closeUnarmed: async id => closed.push(id) })
  assert.equal((await mock.request(bearer, undefined, undefined, abort.signal)).status, 502)
  assert.deepEqual(closed, ["live_test"])
})

test("a malformed media answer closes a known session", async () => {
  const closed = []
  const mock = setup({ providerAnswer: { session: { id: "live_test" }, transport: { type: "webrtc", sdp: "invalid" } }, closeUnarmed: async id => closed.push(id) })
  assert.equal((await mock.request()).status, 502)
  assert.deepEqual(closed, ["live_test"])
})

test('disabled, incompatible or unavailable backend capabilities stop before reservation and provider dispatch',async()=>{
 for(const capabilitiesAnswer of [{protocol:1,responses:false},{protocol:2,responses:true},{ready:true},null]){
  let claims=0,paid=0
  const f=setup({capabilitiesAnswer,claimSetup:async()=>{claims++;return true},onSetup:()=>paid++})
  assert.equal((await f.request()).status,503)
  assert.equal(claims,0);assert.equal(paid,0)
 }
})
