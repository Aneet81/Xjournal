import { createHandler } from "./handler.mjs"

import { talkTestPermit } from "../_shared/talk-test-permit.mjs"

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

Deno.serve(createHandler({
  supabaseURL,
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled, testAttemptID,
  openAIKey, permit,
  dailyOwner: ownerOnly ? Deno.env.get("XJOURNAL_TALK_DAILY_OWNER") ?? "" : undefined,
  admissionKey: ownerOnly ? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "" : undefined,
  outputTokenCap: ownerOnly ? 4096 : undefined,
}))
