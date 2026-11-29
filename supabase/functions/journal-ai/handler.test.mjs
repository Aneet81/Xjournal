import test from "node:test"
import assert from "node:assert/strict"
import { OPENAI_PROJECT_ID } from "../_shared/openai-project.mjs"
import { createHandler } from "./handler.mjs"

const owner = "11111111-1111-4111-8111-111111111111"
const sessionID = "22222222-2222-4222-8222-222222222222"
const consentID = "33333333-3333-4333-8333-333333333333"
const body = (operation = "organization") => ({
  model: operation === "dayMemoryEvidence" ? "gpt-4o-mini" : "gpt-6-luna", store: false,
  instructions: "Synthetic journal task", input: "Synthetic original words.",
  text: { format: { type: "json_schema", strict: true, name: ({ organization: "full_session_journal", reflection: "mirror_daily_finding", dayMemoryEvidence: "single_day_memory" })[operation], schema: { type: "object" } } },
})
function fixture({ account = owner, providerEnabled = true, consents = [consentID], grants,
  onProvider, providerStatus = 200, acquire = true, current = true, releaseFails = false } = {}) {
  let paid = 0, reads = 0, checks = 0, releases = 0
  const handle = createHandler({
    supabaseURL: "https://example.supabase.co", publishableKey: "synthetic-public", openAIKey: "synthetic-server", providerEnabled,
    async rpc(name, params) {
      assert.equal(params.p_owner, account)
      if (name === "release_journal_ai_request") { releases++; if (releaseFails) throw Error("Synthetic release failure"); return null }
      assert.equal(params.p_session, sessionID); assert.equal(params.p_consent, consentID)
      if (name === "acquire_journal_ai_request") return acquire ? "44444444-4444-4444-8444-444444444444" : null
      assert.equal(name, "journal_ai_request_current"); return current
    },
    async fetcher(url, init) {
      const path = new URL(url).pathname
      if (path.endsWith("/user")) return Response.json({ id: account, email_confirmed_at: "yes" })
      if (path.endsWith("/is_journal_owner")) return Response.json(true)
      if (path.endsWith("/journal_gateway_access")) {
        const grant = grants ? grants[Math.min(checks++, grants.length - 1)] : { owner: account, sessionID, expiresAt: Date.now() + 60_000 }
        return Response.json(grant)
      }
      if (path.endsWith("/hwmt_backend_settings")) {
        assert.equal(new URL(url).searchParams.get("user_id"), "eq." + account)
        const id = consents[Math.min(reads++, consents.length - 1)]
        return Response.json(id ? [{ ai_consent_id: id, ai_consent_version: 1 }] : [])
      }
      assert.equal(String(url), "https://api.openai.com/v1/responses")
      assert.equal(init.headers.Authorization, "Bearer synthetic-server")
      assert.equal(init.headers["OpenAI-Project"], OPENAI_PROJECT_ID)
      assert.equal(init.redirect, "error")
      paid++; await onProvider?.(init)
      return Response.json({ status: "completed", id: "synthetic-response", usage: { input_tokens: 1 }, output: [] }, { status: providerStatus })
    },
  })
  return {
    paid: () => paid, releases: () => releases,
    call: (operation = "organization", payload = body(operation), token = "Bearer synthetic.session.jwt", path = "/functions/v1/journal-ai", extra = {}) => handle(new Request("https://example.invalid" + path, {
      method: "POST", headers: { ...(token ? { Authorization: token } : {}), "Content-Type": "application/json", ...(operation ? { "X-Journal-Operation": operation } : {}), ...extra }, body: JSON.stringify(payload),
    })),
  }
}

test("all accounts and supported text operations use the same authenticated provider workflow", async () => {
  for (const account of [owner, "44444444-4444-4444-8444-444444444444"]) {
    for (const operation of ["organization", "reflection", "dayMemoryEvidence"]) {
      const mock = fixture({ account })
      assert.equal((await mock.call(operation)).status, 200)
      assert.equal(mock.paid(), 1)
    }
  }
})

test("signed-out and missing-consent requests cannot spend", async () => {
  const mock = fixture()
  assert.equal((await mock.call("organization", body(), null)).status, 401)
  const denied = fixture({ consents: [null] })
  assert.equal((await denied.call()).status, 403)
  assert.equal(mock.paid() + denied.paid(), 0)
})

test("withdrawal or regrant during authentication cannot dispatch against an old consent", async () => {
  for (const changed of [null, "55555555-5555-4555-8555-555555555555"]) {
    const mock = fixture({ consents: [consentID, changed] })
    assert.equal((await mock.call()).status, 403)
    assert.equal(mock.paid(), 0)
  }
})

test("account or permission changes withhold a late result", async () => {
  const good = { owner, sessionID, expiresAt: Date.now() + 60_000 }
  for (const options of [{ consents: [consentID, consentID, null] }, { grants: [good, good, null] }]) {
    const mock = fixture(options)
    assert.equal((await mock.call()).status, 403)
    assert.equal(mock.paid(), 1)
  }
})

test("unknown operations, provider substitution, tools and background work fail before dispatch", async () => {
  for (const [operation, payload] of [
    ["legacyOrganization", body()], ["constructor", body()],
    ["organization", { ...body(), model: "other" }],
    ["organization", { ...body(), tools: [] }],
    ["organization", { ...body(), background: true }],
    ["organization", { ...body(), reasoning: null }],
  ]) {
    const mock = fixture()
    assert.equal((await mock.call(operation, payload)).status, 400)
    assert.equal(mock.paid(), 0)
  }
})

test("operational stop switch and provider failure preserve honest failure responses", async () => {
  const stopped = fixture({ providerEnabled: false })
  assert.equal((await stopped.call()).status, 503)
  assert.equal(stopped.paid(), 0)
  assert.equal((await fixture({ providerStatus: 429 }).call()).status, 429)
})

test("shared durable coordination gates dispatch and releases only its own claim", async () => {
  for (const options of [{ acquire: false }, { current: false }]) {
    const mock = fixture(options); assert.equal((await mock.call()).status, options.acquire === false ? 429 : 403)
    assert.equal(mock.paid(), 0); assert.equal(mock.releases(), options.acquire === false ? 0 : 1)
  }
  for (const options of [{}, { providerStatus: 429 }, { releaseFails: true }]) {
    const mock = fixture(options); const response = await mock.call()
    assert.equal(response.status, options.providerStatus ?? 200); assert.equal(mock.releases(), 1)
  }
})

test("retained installed-client URL and the common header route share admission", async () => {
  const mock = fixture()
  assert.equal((await mock.call(null, body(), "Bearer synthetic.session.jwt", "/functions/v1/journal-ai/organization")).status, 200)
  assert.equal(mock.paid(), 1); assert.equal(mock.releases(), 1)
  assert.equal((await mock.call("reflection", body("reflection"), "Bearer synthetic.session.jwt", "/functions/v1/journal-ai/organization")).status, 400)
  assert.equal((await mock.call("organization", body(), "Bearer synthetic.session.jwt", "/functions/v1/journal-ai", { "X-Client-Request-Id": "invalid" })).status, 400)
  assert.equal((await mock.call("organization", body(), "Bearer synthetic.session.jwt", "/functions/v1/journal-ai/unknown")).status, 400)
  assert.equal(mock.paid(), 1)
})

test("UUID attempts and retained 64-hex analysis IDs reach the same provider unchanged", async () => {
  for (const id of ["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", "a".repeat(64)]) {
    const mock = fixture({ onProvider: init => assert.equal(init.headers["X-Client-Request-Id"], id) })
    assert.equal((await mock.call("reflection", body("reflection"), "Bearer synthetic.session.jwt", "/functions/v1/journal-ai", { "X-Client-Request-Id": id })).status, 200)
  }
})

test("retained deployed organization schema uses the same lease and provider safeguards", async () => {
  const mock = fixture()
  const old = { ...body(), model: "gpt-4o-mini", max_output_tokens: 4000,
    text: { format: { type: "json_schema", strict: true, name: "journal_sections", schema: { type: "object" } } } }
  assert.equal((await mock.call(null, old, "Bearer synthetic.session.jwt", "/functions/v1/journal-ai/legacyOrganization")).status, 200)
  assert.equal(mock.paid(), 1); assert.equal(mock.releases(), 1)
})
