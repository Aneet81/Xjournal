import { createHandler } from "./handler.mjs"

const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"

Deno.serve(createHandler({
  supabaseURL: Deno.env.get("SUPABASE_URL"),
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled,
  openAIKey: providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined,
}))
