import {createServiceRPC} from "../_shared/service-rpc.mjs"
import { requireOpenAIProject } from "../_shared/openai-project.mjs"
import { createHandler } from "./handler.mjs"

const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"
if (providerEnabled) requireOpenAIProject(Deno.env.get("OPENAI_PROJECT_ID"))
const admin = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")
if (!admin) throw Error("Journal request coordination unavailable")
const rpc=createServiceRPC({base:Deno.env.get("SUPABASE_URL"),key:admin})
Deno.serve(createHandler({
  rpc,
  supabaseURL: Deno.env.get("SUPABASE_URL"),
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  providerEnabled, openAIKey: providerEnabled ? Deno.env.get("OPENAI_API_KEY") : undefined,
}))
