import { createHandler } from "../../supabase/functions/gpt-live-webrtc/handler.mjs"

const handle = createHandler({
  supabaseURL: Deno.env.get("SUPABASE_URL"),
  publishableKey: Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY"),
  // The standalone Safari harness has no durable hosted test permit.
  providerEnabled: false, testAttemptID: undefined, openAIKey: undefined, permit: undefined, armClose: undefined, retainSetup: undefined,
})
const page = await Deno.readTextFile(new URL("./simulator.html", import.meta.url))
Deno.serve({ hostname: "127.0.0.1", port: 8787 }, (request) => {
  if (request.headers.get("Host") !== "127.0.0.1:8787") return new Response(null, { status: 403 })
  const path = new URL(request.url).pathname
  if (path === "/functions/v1/gpt-live-webrtc") {
    if (request.headers.get("Origin") !== "http://127.0.0.1:8787") {
      return new Response(null, { status: 403 })
    }
    return handle(request)
  }
  if (path !== "/" || request.method !== "GET") return new Response(null, { status: 404 })
  return new Response(page, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Content-Security-Policy": "default-src 'none'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; form-action 'none'",
      "Permissions-Policy": "microphone=(self)",
    },
  })
})
