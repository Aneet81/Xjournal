import { requireOpenAIProject } from "../_shared/openai-project.mjs"
import { createHandler } from "./handler.mjs"

// Operational stop switch only; accounts never select a different implementation.
const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"
if (providerEnabled) requireOpenAIProject(Deno.env.get("OPENAI_PROJECT_ID"))
Deno.serve(createHandler({
  supabaseURL: Deno.env.get("SUPABASE_URL"),
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled,
  openAIKey: providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined,
  admissionKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
}))
