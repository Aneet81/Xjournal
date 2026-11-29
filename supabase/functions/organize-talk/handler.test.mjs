import test from "node:test"
import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import { createHandler } from "./handler.mjs"
import { instructions } from "./instructions.mjs"

const owner = "00000000-0000-0000-0000-000000000001"
const sessionID = "00000000-0000-0000-0000-000000000002"
const active = () => ({ owner, sessionID, expiresAt: Date.now() + 60000 })
const transcript = { schemaVersion: 4, conversationID: sessionID, revision: 2, state: "ended", endedAt: 100, transcript: "User: Synthetic journal." }

function fixture({ providerEnabled = true, openAIKey = "server-only", approved = true, userStatus = 200, grants = [active()], payload = transcript, claims = new Map(), admissionStatus = 200, providerStatus = 200, outputTokenCap, providerThrows = false, providerReadFailure = false } = {}) {
  let provider = 0
  let checks = 0
  const handle = createHandler({
    supabaseURL: "https://example.supabase.co", publishableKey: "test-public", providerEnabled: providerEnabled ?? undefined, openAIKey, admissionKey: "test-service", outputTokenCap,
    async fetcher(url, init) {
      const path = new URL(url).pathname
      if (path.endsWith("/auth/v1/user")) return Response.json({ id: owner, email_confirmed_at: "yes" }, { status: userStatus })
      if (path.endsWith("/is_journal_owner")) return Response.json(approved)
      if (path.endsWith("/journal_gateway_access")) return Response.json(grants[Math.min(checks++, grants.length - 1)])
      if (path.endsWith("/reserve_talk_organization") || path.endsWith("/complete_talk_organization") || path.endsWith("/fail_talk_organization")) {
        assert.equal(init.headers.Authorization, "Bearer test-service")
        if (admissionStatus !== 200) return new Response(null, { status: admissionStatus })
        const body = JSON.parse(init.body)
        const identity = [body.p_owner,body.p_conversation,body.p_revision].join("/")
        assert.equal(identity, [owner,sessionID,2].join("/"))
        if (path.endsWith("/fail_talk_organization")) {
          if (claims.get(identity) === null) claims.set(identity, "retryable")
          return Response.json(true)
        }
        if (path.endsWith("/complete_talk_organization")) {
          assert.equal(body.p_claim, sessionID)
          claims.set(identity, body.p_result)
          return Response.json(true)
        }
        if (claims.has(identity)) {
          const result = claims.get(identity)
          if (result === "retryable") { claims.set(identity, null); return Response.json({ status: "reserved", claim: sessionID }) }
          return Response.json(result ? { status: "complete", result } : { status: "pending" })
        }
        claims.set(identity, null)
        return Response.json({ status: "reserved", claim: sessionID })
      }
      if (path.endsWith("/session_conversations")) {
        assert.equal(new URL(url).searchParams.get("record_key"), "eq." + sessionID)
        assert.equal(new URL(url).searchParams.get("revision"), "eq.2")
        assert.equal(new URL(url).searchParams.get("user_id"), "eq." + owner)
        return Response.json(payload ? [{ payload }] : [])
      }
      if (new URL(url).pathname.endsWith("/hwmt_backend_settings")) return Response.json([{ ai_consent_version: 1, ai_consent_id: "77777777-7777-4777-8777-777777777777" }])
      assert.equal(String(url), "https://api.openai.com/v1/responses")
      provider++
      if (providerThrows) throw Error("Synthetic uncertain provider result")
      if (providerReadFailure) return new Response(new ReadableStream({ start(controller) { controller.error(Error("Synthetic response stream failure")) } }), { status: providerStatus })
      assert.equal(init.headers.Authorization, "Bearer server-only")
      const body = JSON.parse(init.body)
      assert.equal(body.model, "gpt-6-luna")
      assert.equal(body.store, false)
      assert.equal(body.max_output_tokens, outputTokenCap ?? 65536)
      assert.equal(body.instructions, instructions)
      assert.equal(body.input, transcript.transcript)
      assert.equal(body.text.format.name, "full_session_journal")
      if (providerStatus !== 200) return new Response(null, { status: providerStatus })
      const fields = Object.fromEntries(body.text.format.schema.required.map(name => [name, name === "rating" ? null : ""]))
      return Response.json({ id: "synthetic-response", status: "completed", output: [{ content: [{ type: "output_text", text: JSON.stringify(fields) }] }] })
    },
  })
  return {
    call: (authorization = "Bearer test.account.signature", input = { sessionID, revision: 2 }) => handle(new Request("https://example.supabase.co/functions/v1/organize-talk", {
      method: "POST", headers: authorization ? { Authorization: authorization, "Content-Type": "application/json" } : {}, body: JSON.stringify(input),
    })),
    providerCalls: () => provider,
  }
}

test("organizes the acknowledged closed owner revision with server credentials", async () => {
  const mock = fixture()
  const result = await mock.call()
  assert.equal(result.status, 200)
  assert.equal((await result.json()).status, "completed")
  assert.equal(mock.providerCalls(), 1)
})

test("denies signed-out, invalid, unapproved, expired and changed access before provider dispatch", async () => {
  assert.equal((await fixture().call(null)).status, 401)
  assert.equal((await fixture({ userStatus: 401 }).call()).status, 401)
  for (const options of [{ approved: false }, { grants: [null] }, { grants: [{ ...active(), expiresAt: 1 }] }, { grants: [active(), null] }]) {
    const mock = fixture(options)
    assert.equal((await mock.call()).status, 403)
    assert.equal(mock.providerCalls(), 0)
  }
})


test("rejects missing, open and stale revisions, and rejects client transcript override", async () => {
  for (const payload of [null, { ...transcript, state: "capturing" }, { ...transcript, revision: 3 }]) {
    const mock = fixture({ payload })
    assert.equal((await mock.call()).status, 409)
    assert.equal(mock.providerCalls(), 0)
  }
  const mock = fixture()
  assert.equal((await mock.call(undefined, { sessionID, revision: 2, transcript: "override" })).status, 400)
  assert.equal(mock.providerCalls(), 0)
})

test("withholds results if caller loses access during organization", async () => {
  const mock = fixture({ grants: [active(), active(), active(), null] })
  assert.equal((await mock.call()).status, 403)
  assert.equal(mock.providerCalls(), 1)
})

test("Edge and existing iPhone organization instructions match", async () => {
  const swift = await readFile(new URL("../../../MirrorJournal/Services/FullTranscriptOrganizer.swift", import.meta.url), "utf8")
  const prompt = swift.match(/static let instructions = """\n([\s\S]*?)\n    """/)[1]
  assert.equal(instructions, prompt.split("\n").map(line => line.slice(4)).join("\n"))
})


test("default-off organizer verifies exact owner revision without contacting OpenAI", async () => {
  for (const options of [{ providerEnabled: null }, { providerEnabled: false, openAIKey: "" }, { providerEnabled: "1" }]) {
    const mock = fixture(options)
    const response = await mock.call()
    assert.equal(response.status, 503)
    assert.deepEqual(await response.json(), { code: "openai_disabled", accessVerified: true, transcriptRevision: 2 })
    assert.equal(mock.providerCalls(), 0)
  }
})

test("disabled organizer still rejects stale revisions and invalid sessions", async () => {
  const stale = fixture({ providerEnabled: false, payload: { ...transcript, revision: 3 } })
  assert.equal((await stale.call()).status, 409)
  assert.equal(stale.providerCalls(), 0)

  for (const options of [{ approved: false }, { grants: [{ ...active(), expiresAt: 1 }] }]) {
    const denied = fixture({ ...options, providerEnabled: false })
    assert.equal((await denied.call()).status, 403)
    assert.equal(denied.providerCalls(), 0)
  }
})


test("independent organizers racing for one revision dispatch once and reuse the completed result", async () => {
  const claims = new Map()
  const a = fixture({ claims, outputTokenCap: 256 })
  const b = fixture({ claims, outputTokenCap: 256 })
  const results = await Promise.all([a.call(), b.call()])
  assert.deepEqual(results.map(r => r.status).sort(), [200, 429])
  const retry = await b.call()
  assert.equal(retry.status, 200)
  const result = await retry.json()
  assert.equal(result.id, "synthetic-response")
  assert.deepEqual(result, await results.find(r => r.status === 200).json())
  assert.equal(a.providerCalls() + b.providerCalls(), 1)
})

test("unavailable admission or invalid token cap fails closed before provider", async () => {
  for (const options of [{ admissionStatus: 503 }, { outputTokenCap: 65537 }]) {
    const mock = fixture(options)
    assert.equal((await mock.call()).status, 503)
    assert.equal(mock.providerCalls(), 0)
  }
})

test("an uncertain provider attempt keeps its reservation and retry does not redispatch", async () => {
  const mock = fixture({ providerThrows: true })
  assert.equal((await mock.call()).status, 502)
  assert.equal((await mock.call()).status, 429)
  assert.equal(mock.providerCalls(), 1)
})

test("known provider rejection retries and a completed retry is reused", async () => {
  const claims = new Map()
  const failure = fixture({ claims, providerStatus: 429 })
  assert.equal((await failure.call()).status, 429)
  const retry = fixture({ claims })
  assert.equal((await retry.call()).status, 200)
  assert.equal(retry.providerCalls(), 1)
  const replay = fixture({ claims })
  assert.equal((await replay.call()).status, 200)
  assert.equal(replay.providerCalls(), 0)
})

test("a failed provider response stream remains uncertain and does not dispatch twice", async () => {
  const mock = fixture({ providerReadFailure: true })
  assert.equal((await mock.call()).status, 502)
  assert.equal((await mock.call()).status, 429)
  assert.equal(mock.providerCalls(), 1)
})

test("a known rejection remains retryable when discarding its response body fails", async () => {
  const mock = fixture({ providerReadFailure: true, providerStatus: 429 })
  assert.equal((await mock.call()).status, 429)
  assert.equal((await mock.call()).status, 429)
  assert.equal(mock.providerCalls(), 2)
})
