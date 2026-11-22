import test from "node:test"
import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import { createHandler } from "./handler.mjs"
import { instructions } from "./instructions.mjs"

const attemptID = "00000000-0000-0000-0000-000000000004"
const owner = "00000000-0000-0000-0000-000000000001"
const sessionID = "00000000-0000-0000-0000-000000000002"
const active = () => ({ owner, sessionID, expiresAt: Date.now() + 60000 })
const transcript = { schemaVersion: 4, conversationID: sessionID, revision: 2, state: "ended", endedAt: 100, transcript: "User: Synthetic journal." }

function fixture({ providerEnabled = true, testAttemptID = providerEnabled === true ? attemptID : undefined, testHeader = testAttemptID, openAIKey = "server-only", approved = true, userStatus = 200, grants = [active()], payload = transcript, permit = async () => true } = {}) {
  let provider = 0
  let checks = 0
  const handle = createHandler({
    supabaseURL: "https://example.supabase.co", publishableKey: "test-public", providerEnabled: providerEnabled ?? undefined, testAttemptID, openAIKey, permit,
    async fetcher(url, init) {
      const path = new URL(url).pathname
      if (path.endsWith("/auth/v1/user")) return Response.json({ id: owner, email_confirmed_at: "yes" }, { status: userStatus })
      if (path.endsWith("/is_journal_owner")) return Response.json(approved)
      if (path.endsWith("/journal_gateway_access")) return Response.json(grants[Math.min(checks++, grants.length - 1)])
      if (path.endsWith("/session_conversations")) {
        assert.equal(new URL(url).searchParams.get("record_key"), "eq." + sessionID)
        assert.equal(new URL(url).searchParams.get("revision"), "eq.2")
        assert.equal(new URL(url).searchParams.get("user_id"), "eq." + owner)
        return Response.json(payload ? [{ payload }] : [])
      }
      assert.equal(String(url), "https://api.openai.com/v1/responses")
      provider++
      assert.equal(init.headers.Authorization, "Bearer server-only")
      const body = JSON.parse(init.body)
      assert.equal(body.model, "gpt-6-luna")
      assert.equal(body.store, false)
      assert.equal(body.max_output_tokens, 4096)
      assert.equal(body.instructions, instructions)
      assert.equal(body.input, transcript.transcript)
      assert.equal(body.text.format.name, "full_session_journal")
      return Response.json({ status: "completed", output: [] })
    },
  })
  return {
    call: (authorization = "Bearer test.account.signature", input = { sessionID, revision: 2 }) => handle(new Request("https://example.supabase.co/functions/v1/organize-talk", {
      method: "POST", headers: { ...(authorization ? { Authorization: authorization } : {}), ...(testHeader ? { "X-Xjournal-Talk-Test": testHeader } : {}), "Content-Type": "application/json" }, body: JSON.stringify(input),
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
  const mock = fixture({ grants: [active(), active(), null] })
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

test("one claimed organizer attempt is consumed even when delivery fails", async () => {
  let unused = true
  const mock = fixture({ grants: [active(), active(), null], permit: async (operation, grant, id) => {
    assert.equal(operation, "organize")
    assert.equal(grant.owner, owner)
    assert.equal(id, sessionID)
    const allowed = unused
    unused = false
    return allowed
  } })
  assert.equal((await mock.call()).status, 403)
  assert.equal(mock.providerCalls(), 1)
  // A new function instance with the same shared store does not get another paid attempt.
  const retry = fixture({ permit: async () => unused })
  assert.equal((await retry.call()).status, 409)
  assert.equal(retry.providerCalls(), 0)
})

test("ordinary organization never claims or dispatches an armed Talk test", async () => {
  const mock = fixture({ testHeader: null, permit: async () => assert.fail("Ordinary call reached test permit") })
  assert.equal((await mock.call()).status, 503)
  assert.equal(mock.providerCalls(), 0)
})

test("disabled hosted verification claims only one organizer request for the exact revision", async () => {
  let claimed = false
  const mock = fixture({ providerEnabled: false, testAttemptID: attemptID, permit: async () => {
    if (claimed) return false
    claimed = true
    return true
  } })
  assert.deepEqual(await (await mock.call()).json(), {
    code: "openai_disabled", accessVerified: true, transcriptRevision: 2, permitClaimed: true,
  })
  assert.equal((await mock.call()).status, 409)
  assert.equal(mock.providerCalls(), 0)
})
