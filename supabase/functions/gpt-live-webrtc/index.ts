import { createRemoteVoiceQuota } from "./voice-quota.mjs"
import { createHandler } from "./handler.mjs"

import { talkTestPermit } from "../_shared/talk-test-permit.mjs"
import { talkCutoff } from "../_shared/talk-cutoff.mjs"
import { attachTalkSideband } from "./sideband.ts"

declare const EdgeRuntime: { waitUntil(promise: Promise<void>): void }

const mode = Deno.env.get("XJOURNAL_TALK_TEST_MODE")
const daily = mode === "daily"
const ownerMode = mode === "owner"
const ownerOnly = daily || ownerMode
const providerEnabled = (ownerOnly || mode === "live") && Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"
const testAttemptID = mode === "verify" || (!ownerOnly && providerEnabled) ? Deno.env.get("XJOURNAL_TALK_TEST_ATTEMPT_ID") : undefined

const supabaseURL = Deno.env.get("SUPABASE_URL")
const openAIKey = providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined
const permit = (mode === "verify" || (!ownerOnly && providerEnabled)) ? talkTestPermit({
  supabaseURL, serviceKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
  attemptID: testAttemptID, mode,
}) : undefined

const retainSetup = typeof EdgeRuntime === "undefined" ? undefined : (promise: Promise<void>) => EdgeRuntime.waitUntil(promise)

const dailyOwner = ownerOnly ? Deno.env.get("XJOURNAL_TALK_DAILY_OWNER") ?? "" : undefined
const dailyQuota = daily ? createRemoteVoiceQuota({
  base: supabaseURL, serviceKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
  supervisorURL: Deno.env.get("XJOURNAL_TALK_CUTOFF_URL"),
  secret: Deno.env.get("XJOURNAL_TALK_CUTOFF_SECRET"), hosted: true,
}) : undefined

async function ownerClaim(owner: string, talk: string, signal: AbortSignal) {
  const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")
  if (!secret) throw Error("Talk setup claim unavailable")
  const response = await fetch(new URL("/rest/v1/rpc/claim_owner_talk_setup", supabaseURL), {
    method: "POST", redirect: "error", signal,
    headers: { apikey: secret, Authorization: "Bearer " + secret, "Content-Type": "application/json" },
    body: JSON.stringify({ p_owner: owner, p_talk: talk }),
  })
  if (!response.ok) throw Error("Talk setup claim unavailable")
  return await response.json() === true
}

async function closeUnarmed(id: string) {
  const peer = await attachTalkSideband(id, openAIKey!)
  let timeout: ReturnType<typeof setTimeout> | undefined
  try {
    await peer.closeSession()
    await Promise.race([peer.closed, new Promise<void>(resolve => { timeout = setTimeout(resolve, 5000) })])
    if (!peer.confirmed()) throw Error("Fallback close unconfirmed")
  } finally {
    clearTimeout(timeout)
    peer.dispose()
  }
}

Deno.serve(createHandler({
  supabaseURL,
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled, testAttemptID,
  openAIKey, permit, retainSetup, dailyOwner, dailyQuota,
  ownerClaim: ownerMode ? ownerClaim : undefined,
  closeUnarmed: ownerOnly && providerEnabled ? closeUnarmed : undefined,
  armClose: !ownerOnly && providerEnabled && openAIKey ? talkCutoff({
    attach: (id: string) => attachTalkSideband(id, openAIKey),
    waitUntil: retainSetup,
  }) : undefined,
}))
