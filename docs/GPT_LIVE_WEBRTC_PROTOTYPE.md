# Private GPT-Live WebRTC prototype

**Document purpose:** Document the private setup endpoint and the simulator connectivity test.

The Edge Function in `supabase/functions/gpt-live-webrtc` verifies the Supabase access token with Auth, then calls the existing `is_journal_owner` RPC using the same token. Only a literal approval permits setup. The server sends the SDP offer to OpenAI's GPT-Live session endpoint with its project key and returns the SDP answer and opaque session ID. The peer sends microphone audio and receives generated speech on WebRTC media tracks. The setup function does not relay those tracks. Session configuration uses Xjournal’s current GPT-Live model and Meridian voice. The event channel allows session start and close notifications, input and output transcript deltas, and the close command. The page uses nonblank deltas to show whether speech was recognized and a reply transcript arrived. It neither displays nor saves the words. Its Safari audio indicator reports browser playback state. Audible output still requires listening.

The separate simulator Safari page uses synthetic conversation context. It exercises connection and teardown. Xjournal's native Talk workflow continues to use its existing transport, prompts, captions, recall and journal saving. Native WebRTC integration would need to preserve consent and sign-out teardown, local audio recovery, caption capture, recall delegation and usage confirmation. The prototype checks approval at setup. Public operation would also require a server-side usage limit and active-call revocation strategy.

The upstream request uses `POST /v1/live/sessions` with a JSON body containing `session` and `transport`. It sends the SDP as a JSON string under `transport.sdp`, uses `transport.type: "webrtc"` and omits `session.type`. Server event selectors are objects with a `type` field. Meridian and `store: false` are explicit. On HTTP 400 the handler can log the exact parameter path if it matches a fixed list of request field names. The browser receives a generic setup error. [OpenAI Live session creation reference](https://developers.openai.com/api/reference/resources/live/methods/create)

## Simulated check

Run `node --test supabase/functions/gpt-live-webrtc/handler.test.mjs` with Node 22 or later. The tests call the Edge Function handler with simulated Supabase and OpenAI HTTP responses. No credentials or network access are needed.

## One real simulator call

1. Start a disposable local Supabase instance with Xjournal’s owner-approval RPC and an existing confirmed test account on its owner allowlist. Obtain a short-lived access token by signing in to that account. Use synthetic speech.
2. After approval for a billable test, inject a GPT-Live-enabled project key into the local server environment using your secret manager. Set `SUPABASE_URL` to the local Auth and REST gateway and supply its publishable or anon key in `SUPABASE_PUBLISHABLE_KEY` or `SUPABASE_ANON_KEY`. Run the same handler the Edge Function uses through the loopback-only Deno runner below.
3. Open `http://127.0.0.1:8787` in simulator Safari. Enter only the test account access token into the masked field, select **Start test call**, and grant microphone access. Check that a short spoken prompt produces a Meridian reply. The audio controls can start playback if Safari blocks autoplay. Select **End call** and check for **Call ended.** The page allows up to one minute of connected conversation before requesting close.

```sh
deno run --allow-env=SUPABASE_URL,SUPABASE_PUBLISHABLE_KEY,SUPABASE_ANON_KEY,OPENAI_API_KEY \
  --allow-read=scripts/gpt-live-webrtc/simulator.html \
  --allow-net=127.0.0.1,api.openai.com:443 scripts/gpt-live-webrtc/serve.ts
```

The command assumes the local Supabase URL uses `127.0.0.1`. The simulator test needs outbound WebRTC access as well as the setup request. OpenAI documents that default session setup itself can incur charges. Keep the server on loopback and stop it after the test. [OpenAI GPT-Live WebRTC guide](https://developers.openai.com/api/docs/guides/voice-webrtc) · [Supabase Edge Function authentication](https://supabase.com/docs/guides/functions/auth)
