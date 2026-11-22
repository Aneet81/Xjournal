import { createHandler } from "./handler.mjs"

import { talkTestPermit } from "../_shared/talk-test-permit.mjs"
import { talkCutoff } from "../_shared/talk-cutoff.mjs"
import { attachTalkSideband } from "./sideband.ts"

declare const EdgeRuntime: { waitUntil(promise: Promise<void>): void }

const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"

const supabaseURL = Deno.env.get("SUPABASE_URL")
const openAIKey = providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined
const permit = providerEnabled ? talkTestPermit({
  supabaseURL, serviceKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
  attemptID: Deno.env.get("XJOURNAL_TALK_TEST_ATTEMPT_ID"),
}) : undefined

const retainSetup = typeof EdgeRuntime === "undefined" ? undefined : (promise: Promise<void>) => EdgeRuntime.waitUntil(promise)

Deno.serve(createHandler({
  supabaseURL,
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled,
  openAIKey, permit, retainSetup,
  armClose: providerEnabled && openAIKey ? talkCutoff({
    attach: (id: string) => attachTalkSideband(id, openAIKey),
    waitUntil: retainSetup,
  }) : undefined,
}))
