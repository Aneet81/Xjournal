import test from "node:test"
import assert from "node:assert/strict"
import { checkTalkAccess, sameTalkAccess } from "./talk-access.mjs"

const owner = "11111111-1111-4111-8111-111111111111"
const sessionID = "22222222-2222-4222-8222-222222222222"
const consentID = "33333333-3333-4333-8333-333333333333"
const base = new URL("https://synthetic.supabase.co")
const headers = { Authorization: "Bearer synthetic.session.jwt", apikey: "synthetic-public" }

function access({ rows = [{ ai_consent_version: 1, ai_consent_id: consentID }], expiresAt = Date.now() + 60_000, delay = 0 } = {}) {
  return checkTalkAccess(base, headers, undefined, async url => {
    const path = url.pathname
    if (path.endsWith("/user")) return Response.json({ id: owner, email_confirmed_at: "yes" })
    if (path.endsWith("/is_journal_owner")) return Response.json(true)
    if (path.endsWith("/journal_gateway_access")) return Response.json({ owner, sessionID, expiresAt })
    assert.equal(path, "/rest/v1/hwmt_backend_settings")
    assert.equal(url.searchParams.get("user_id"), "eq." + owner)
    if (delay) await new Promise(resolve => setTimeout(resolve, delay))
    return Response.json(rows)
  })
}

test("all AI routes share account-owned exact combined consent", async () => {
  const result = await access()
  assert.equal(result.grant.owner, owner)
  assert.equal(result.grant.consentID, consentID)
  assert.equal(sameTalkAccess(result.grant, { ...result.grant, consentID: "44444444-4444-4444-8444-444444444444" }), false)
})

test("missing, malformed and old consent never admits AI", async () => {
  for (const rows of [[], [null], [{}], [{ ai_consent_version: 0, ai_consent_id: consentID }], [{ ai_consent_version: 1, ai_consent_id: "invalid" }]]) {
    assert.equal((await access({ rows })).status, 403)
  }
})

test("authority that expires during consent lookup cannot dispatch or deliver", async () => {
  assert.equal((await access({ expiresAt: Date.now() + 10, delay: 30 })).status, 403)
})
