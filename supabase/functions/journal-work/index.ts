import {createServiceRPC} from "../_shared/service-rpc.mjs"
import {createHandler} from './handler.mjs'
const base=Deno.env.get('SUPABASE_URL')!
const key=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
if(!key)throw Error('Work coordination unavailable')
const rpc=createServiceRPC({base,key})
Deno.serve(createHandler({supabaseURL:base,publishableKey:Deno.env.get('SUPABASE_PUBLISHABLE_KEY')??Deno.env.get('SUPABASE_ANON_KEY'),rpc,
 providerEnabled:Deno.env.get('XJOURNAL_TALK_OPENAI_ENABLED')==='1'}))
