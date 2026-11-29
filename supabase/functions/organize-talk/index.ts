import {createServiceRPC} from "../_shared/service-rpc.mjs"
import { requireOpenAIProject } from "../_shared/openai-project.mjs"
import { createHandler } from "./handler.mjs"

// Operational stop switch only; accounts never select a different implementation.
const providerEnabled = Deno.env.get("XJOURNAL_TALK_OPENAI_ENABLED") === "1"
if (providerEnabled) requireOpenAIProject(Deno.env.get("OPENAI_PROJECT_ID"))
const base=Deno.env.get("SUPABASE_URL")!
const admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
if(!admin)throw Error("Work coordination unavailable")
const rpc=createServiceRPC({base,key:admin})
Deno.serve(createHandler({supabaseURL:base,publishableKey:Deno.env.get("SUPABASE_PUBLISHABLE_KEY")??Deno.env.get("SUPABASE_ANON_KEY"),providerEnabled,rpc}))
