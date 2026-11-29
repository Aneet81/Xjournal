import { requireOpenAIProject } from "../_shared/openai-project.mjs"
import { createHandler } from "./handler.mjs"

const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"
if (providerEnabled) requireOpenAIProject(Deno.env.get("OPENAI_PROJECT_ID"))
const admin = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")
if (!admin) throw Error("Journal request coordination unavailable")
async function rpc(name: string, params: unknown, signal: AbortSignal) {
  const response = await fetch(new URL("/rest/v1/rpc/" + name, Deno.env.get("SUPABASE_URL")), {
    method: "POST", redirect: "error", signal,
    headers: { apikey: admin!, Authorization: "Bearer " + admin, "Content-Type": "application/json" },
    body: JSON.stringify(params),
  })
  if (!response.ok) throw Error("Journal request coordination unavailable")
  return response.json()
}
Deno.serve(createHandler({
  rpc,
  supabaseURL: Deno.env.get("SUPABASE_URL"),
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled, openAIKey: providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined,
}))
