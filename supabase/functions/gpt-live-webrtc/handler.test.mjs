import test from "node:test"
import assert from "node:assert/strict"
import { createHandler } from "./handler.mjs"
import { talkCutoff, talkLimitMS } from "../_shared/talk-cutoff.mjs"

const sdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
const bearer = "Bearer test.account.signature"
const attemptID = "00000000-0000-0000-0000-000000000004"
const owner = "00000000-0000-0000-0000-000000000001"
const talkID = "00000000-0000-0000-0000-000000000003"
const active = () => ({ owner, sessionID: "00000000-0000-0000-0000-000000000002", expiresAt: Date.now() + 60000 })
const key = "test-server-only-key"

function setup({ providerEnabled = true, testAttemptID = providerEnabled === true ? attemptID : undefined, testHeader = testAttemptID, openAIKey = key, userStatus = 200, approved = true, grant = active(), refreshedGrant = grant, providerStatus = 201, providerAnswer, permit = async () => true, armClose = async () => {}, now, retainSetup, onProvider, daily } = {}) {
  const calls = []
  const logged = []
  let checks = 0
  const handler = createHandler({
    supabaseURL: "https://example.supabase.co",
    publishableKey: "test-anon",
    providerEnabled: providerEnabled ?? undefined, testAttemptID, permit, armClose, now, retainSetup,
    openAIKey, ...daily,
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
      await onProvider?.(options)
      return Response.json(providerAnswer ?? {
        session: { id: "live_test", unexpected: key },
        transport: { type: "webrtc", sdp, unexpected: key },
      }, { status: providerStatus })
    },
  })
  const request = (authorization = bearer, offer = JSON.stringify({ sdp, talkID, instructions: "", input: [{ content: [{ text: "" }] }] }), contentType = "application/json", signal) => handler(new Request("http://localhost/call", {
    signal,
    method: "POST",
    headers: { ...(authorization ? { Authorization: authorization } : {}), ...(testHeader ? { "X-Xjournal-Talk-Test": testHeader } : {}), "Content-Type": contentType },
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
      instructions: "", input: [{ role: "developer", content: [{ type: "input_text", text: "" }] }],
      delegation: { type: "client", acknowledgement_delay_ms: 800 },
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
  assert.equal((await request(bearer, "not SDP", "application/sdp")).status, 400)
  assert.equal((await request(bearer, sdp + "a".repeat(65536), "application/sdp")).status, 413)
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
    providerEnabled: true, testAttemptID: attemptID, permit: async () => true, armClose: async () => {},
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
    sdp, talkID, instructions: "Use synthetic journal context.", input, model: "ignored", voice: "ignored",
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
  assert.equal((await request(bearer, JSON.stringify({ sdp, talkID, instructions: [] }), "application/json")).status, 400)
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

test("one admitted setup ends the mock session exactly at the server cutoff", async () => {
  let time = 20
  const timers = []
  const tasks = []
  const commands = []
  const events = []
  let callsAllowed = 1
  let open = true
  let settle
  const closed = new Promise(resolve => { settle = resolve })
  const armClose = talkCutoff({
    now: () => time,
    sleep: ms => new Promise(resolve => timers.push({ at: time + ms, resolve })),
    waitUntil: task => tasks.push(task),
    async attach(id) {
      assert.equal(id, "live_test")
      return {
        closed, confirmed: () => !open,
        async closeSession() { commands.push(time); open = false; settle() },
        dispose() {},
      }
    },
    reportEvent: (event, elapsedMS) => events.push([event, elapsedMS]),
    reportFailure: () => assert.fail("Mock cutoff was not confirmed"),
  })
  const { request, calls } = setup({
    now: () => time, armClose,
    permit: async operation => operation === "ready" || callsAllowed-- > 0,
  })
  assert.deepEqual((await Promise.all([request(), request()])).map(result => result.status).sort(), [201, 409])
  const advance = async to => {
    time = to
    for (const timer of timers.filter(timer => timer.at <= time)) timer.resolve()
    await new Promise(resolve => setImmediate(resolve))
  }
  await advance(20 + talkLimitMS - 1)
  assert.equal(open, true)
  assert.deepEqual(commands, [])
  await advance(20 + talkLimitMS)
  await Promise.all(tasks)
  assert.equal(open, false)
  assert.deepEqual(commands, [20 + talkLimitMS])
  assert.deepEqual(events, [["sideband_attached", 0], ["cutoff_close_requested", talkLimitMS], ["cutoff_close_confirmed", talkLimitMS]])
  assert.equal((await request()).status, 409)
  assert.equal(calls.filter(call => call.url === "https://api.openai.com/v1/live/sessions").length, 1)
})

test("setup retry after a provider failure does not dispatch again", async () => {
  let unused = true
  const { request, calls } = setup({ providerStatus: 502, permit: async () => {
    const allowed = unused
    unused = false
    return allowed
  } })
  assert.equal((await request()).status, 502)
  assert.equal((await request()).status, 409)
  assert.equal(calls.filter(call => call.url === "https://api.openai.com/v1/live/sessions").length, 1)
})

test("a failed cutoff attachment never releases the SDP answer", async () => {
  const { request } = setup({ armClose: async () => { throw Error("offline") } })
  assert.equal((await request()).status, 502)
})

test("a client disconnect after dispatch still arms the cutoff for the returned session", async () => {
  const client = new AbortController()
  const tasks = []
  const armed = []
  const { request } = setup({
    onProvider(options) {
      client.abort()
      assert.equal(options.signal.aborted, false)
    },
    retainSetup: task => tasks.push(task),
    armClose: async id => { armed.push(id) },
  })
  assert.equal((await request(undefined, undefined, undefined, client.signal)).status, 502)
  await Promise.all(tasks)
  assert.deepEqual(armed, ["live_test"])
})

test("an ordinary or differently tagged call cannot arm the test watchdog", async () => {
  for (const testHeader of [null, "wrong"]) {
    const { request, calls } = setup({ testHeader,
      permit: async () => assert.fail("Ordinary call reached the test permit"),
      armClose: async () => assert.fail("Ordinary call armed the watchdog"),
    })
    assert.equal((await request()).status, 503)
    assert.ok(calls.every(call => !call.url.includes("api.openai.com")))
  }
})

test("the disabled hosted verification can claim setup once without OpenAI", async () => {
  const claims = new Set()
  const { request, calls } = setup({ providerEnabled: false, testAttemptID: attemptID,
    permit: async operation => {
      if (claims.has(operation)) return false
      claims.add(operation)
      return true
    },
  })
  assert.deepEqual(await (await request()).json(), { code: "openai_disabled", accessVerified: true, permitClaimed: true })
  assert.equal((await request()).status, 409)
  assert.deepEqual([...claims], ["setup", "ready"])
  assert.ok(calls.every(call => !call.url.includes("api.openai.com")))
})

test("daily setup withholds SDP and closes the known provider session when registration fails", async () => {
  const closed = []
  const dailyQuota = {
    isReady: async () => true,
    reserve: async (grantedOwner, _signal, id) => {
      assert.equal(grantedOwner, owner)
      assert.equal(id, talkID)
      return { id, deadline: Date.now() + 60000 }
    },
    supervise: async () => { throw Error("mock supervisor offline") },
    settle: () => assert.fail("Unknown provider usage must stay reserved"),
  }
  const mock = setup({ testHeader: null, daily: {
    dailyOwner: owner, dailyQuota, testAttemptID: undefined, permit: undefined, armClose: undefined,
    closeUnarmed: async id => closed.push(id),
  } })
  const result = await mock.request()
  assert.equal(result.status, 502)
  assert.deepEqual(await result.json(), { error: "Voice cutoff registration failed" })
  assert.deepEqual(closed, ["live_test"])
})

test("daily setup releases a short reservation before provider dispatch", async () => {
  const released = []
  const dailyQuota = {
    isReady: async () => true,
    reserve: async () => ({ id: talkID, deadline: Date.now() + 20000 }),
    settle: async (id, seconds) => released.push([id, seconds]),
  }
  const mock = setup({ testHeader: null, daily: {
    dailyOwner: owner, dailyQuota, testAttemptID: undefined, permit: undefined, armClose: undefined,
    closeUnarmed: () => assert.fail("No provider call was started"),
  }, onProvider: () => assert.fail("Short reservation must not dispatch") })
  assert.equal((await mock.request()).status, 429)
  assert.deepEqual(released, [[talkID, 0]])
})

test("an unavailable daily worker blocks reservation and provider dispatch", async () => {
  for (const enabled of [true, false]) {
    const mock = setup({ testHeader: null, providerEnabled: enabled, daily: {
      dailyOwner: owner, testAttemptID: undefined, permit: undefined, armClose: undefined,
      dailyQuota: {
        isReady: async () => false,
        reserve: () => assert.fail("An offline worker cannot consume quota"),
      },
      closeUnarmed: () => assert.fail("No provider session was started"),
    }, onProvider: () => assert.fail("An offline worker cannot reach OpenAI") })
    const response = await mock.request()
    assert.equal(response.status, 503)
    assert.deepEqual(await response.json(), enabled
      ? { code: "cutoff_unavailable" }
      : { code: "openai_disabled", accessVerified: true, cutoffReady: false })
  }
})

test("unlimited owner setup claims once and uses no cutoff or daily quota", async () => {
  let claimed = false, dispatched = 0
  const mock = setup({ testHeader: null, daily: {
    dailyOwner: owner, testAttemptID: undefined, permit: undefined, armClose: undefined,
    ownerClaim: async (granted, id) => {
      assert.equal(granted, owner)
      assert.equal(id, talkID)
      if (claimed) return false
      claimed = true
      return true
    },
    closeUnarmed: () => assert.fail("A valid owner call must not be closed by setup"),
  }, now: () => 120_000 * (dispatched + 1), onProvider: () => dispatched++ })
  assert.equal((await mock.request()).status, 201)
  assert.equal((await mock.request()).status, 409)
  assert.equal(dispatched, 1)
})

test("unlimited owner mode rejects a different approved account", async () => {
  const mock = setup({ testHeader: null, daily: {
    dailyOwner: talkID, testAttemptID: undefined, permit: undefined, armClose: undefined,
    ownerClaim: () => assert.fail("Other accounts cannot claim"),
    closeUnarmed: () => assert.fail("No call should start"),
  }, onProvider: () => assert.fail("Other accounts cannot reach OpenAI") })
  assert.equal((await mock.request()).status, 403)
})
