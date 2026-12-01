import { supervisorClient } from "../_shared/supervisor-client.mjs"
import { requireOpenAIProject } from "../_shared/openai-project.mjs"
import { createHandler } from "./handler.mjs"

import { attachTalkSideband } from "./sideband.ts"

declare const EdgeRuntime: { waitUntil(promise: Promise<void>): void }

const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"
if (providerEnabled) requireOpenAIProject(Deno.env.get("OPENAI_PROJECT_ID"))
const supabaseURL = Deno.env.get("SUPABASE_URL")
const openAIKey = providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined
const retainSetup = typeof EdgeRuntime === "undefined" ? undefined : (promise: Promise<void>) => EdgeRuntime.waitUntil(promise)

async function claimSetup(owner: string, talk: string, signal: AbortSignal) {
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
  providerEnabled, openAIKey, retainSetup, claimSetup,
  createSession: providerEnabled ? supervisorClient({ url: Deno.env.get("JOURNAL_SUPERVISOR_URL"), secret: Deno.env.get("JOURNAL_SERVICE_SECRET") }) : undefined,
  closeUnarmed: providerEnabled ? closeUnarmed : undefined,
}))
