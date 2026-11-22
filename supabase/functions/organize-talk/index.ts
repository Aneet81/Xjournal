import { createHandler } from "./handler.mjs"

Deno.serve(createHandler({
  supabaseURL: Deno.env.get("SUPABASE_URL"),
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  openAIKey: Deno.env.get("OPENAI_API_KEY"),
}))
