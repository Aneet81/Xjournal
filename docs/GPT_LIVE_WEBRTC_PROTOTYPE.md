# Private GPT-Live WebRTC prototype

**Document purpose:** Document the private setup endpoint and the simulator connectivity test.

The Edge Function in `supabase/functions/gpt-live-webrtc` verifies the Supabase access token with Auth, then calls the existing `is_journal_owner` RPC using the same token. Only a literal approval permits setup. The server sends the SDP offer to OpenAI's GPT-Live session endpoint with its project key and returns the SDP answer and opaque session ID. The peer sends microphone audio and receives generated speech on WebRTC media tracks. The setup function does not relay those tracks. Session configuration uses Xjournal’s current GPT-Live model and Meridian voice. The event channel allows session start and close notifications, input and output transcript deltas, and the close command. The page uses nonblank deltas to show whether speech was recognized and a reply transcript arrived. It neither displays nor saves the words. Its Safari audio indicator reports browser playback state. Audible output still requires listening.

The Safari page is a separate transport test. Mac Safari passed an approved live call, including audible Meridian speech and confirmed closure. The simulator microphone failed before capture.

The [gateway authorization review](GATEWAY_SESSION_ACCESS_REVIEW.md) records the hosted catalog check and the mock HTTPS preflight.

## Native Debug opt-in

The current Talk transport is the default. To opt in on a Debug build, use a local Xcode Run scheme and set `JOURNAL_WEBRTC_SETUP_URL` to the full HTTPS URL of the owner-controlled test server at `/functions/v1/gpt-live-webrtc`. The iPhone must trust the server certificate. Configure the existing `JOURNAL_AI_GATEWAY_URL` build setting for recall and journal organization, and use the existing approved Supabase account. The setup request includes the Supabase access token and bounded journal startup context. The test server must preserve the existing owner check and keep the OpenAI key in its own environment. Release builds skip the Debug environment override and can select WebRTC using the two hosted endpoints below. A distributable build still needs verification of the pinned WebRTC framework and release artifact.

The native peer handles microphone and speaker media and feeds the ordinary Live session JSON events to the existing Talk coordinator. The coordinator still owns captions, pinned day, cloud checkpoint, organization and the journal receipt. The server fixes the model, Meridian voice, storage flag and recall event permissions. This Debug transport retains captions on interruption. It currently lacks the CAF fallback, native playback observations and silence steering used by the default path. End mutes the WebRTC microphone immediately and uses the existing server acknowledgment and close watchdog. Account and consent changes close the native peer locally. Server-side active-call revocation and usage limits remain open.

The mock exercises caption-to-journal behavior and duplicate close handling. The owner’s physical iPhone test covered native connection, audible Meridian playback, graceful End and one journal entry after reopening. See [Status](STATUS.md#private-gpt-live-webrtc) for evidence. Bluetooth and lock-screen routing, historical recall, and sign-out and consent withdrawal during a call still need targeted checks.

The upstream request uses `POST /v1/live/sessions` with a JSON body containing `session` and `transport`. It sends the SDP as a JSON string under `transport.sdp`, uses `transport.type: "webrtc"` and omits `session.type`. Server event selectors are objects with a `type` field. The native JSON request additionally carries bounded startup context. The Safari test continues to send raw SDP to the setup server for its synthetic prompt. Meridian and `store: false` are explicit. On HTTP 400 the handler can log the exact parameter path if it matches a fixed list of request field names. The browser receives a generic setup error. [OpenAI Live session creation reference](https://developers.openai.com/api/reference/resources/live/methods/create)

## Hosted TestFlight gate

Keep Tailscale and developer Mac endpoints in local Debug configuration. Set `JOURNAL_WEBRTC_SETUP_ENDPOINT` to the project HTTPS route ending in `/functions/v1/gpt-live-webrtc` and `JOURNAL_TALK_ORGANIZATION_ENDPOINT` to its `/functions/v1/organize-talk` route. Both must match the configured `SUPABASE_URL` on `supabase.co` and use its publishable key. Incomplete or mismatched configuration leaves the existing transport selection in place. The separate `JOURNAL_AI_GATEWAY_URL` still controls existing recall, typed, and reflection requests.

Both functions verify `journal_gateway_access` before sending anything to OpenAI. The organizer accepts a session ID and revision, reads the closed schema-4 transcript under the caller's RLS, and returns the existing structured response. A confirmed transcript is the acknowledged frozen revision, which may include finalized captions from an interrupted call. Local consent and the existing iPhone receipt still gate application. The function uses a 120-second overall deadline and has no database writes. An uncertain provider outcome can incur another charge on retry even though the journal contribution is applied once.

Configuration and deployment require separate approval. Keep `XJOURNAL_TALK_OPENAI_ENABLED` unset for the hosted access check. Only the exact value `1` enables OpenAI for these two functions. With the switch off, an approved complete request returns HTTP 503 with `code: openai_disabled` and `accessVerified: true`. The organizer also returns the verified transcript revision. Invalid or unapproved sessions and incorrect revisions still fail their normal checks. The disabled path does not read the project OpenAI key or call the provider. Verify both routes with real hosted JWTs and the publishable key, including platform auth behavior, owner isolation and exact transcript revision lookup. Run the mocked handlers with `node --test supabase/functions/{gpt-live-webrtc,organize-talk}/handler.test.mjs`.

The [release resource gate](RELEASE_RESOURCE_PRIVACY.md#pinned-webrtc-framework) covers the pinned framework. Verify the signed archive and final exported app, and check their packaged endpoint values against the approved hosted URLs. Before inviting testers, run one owner-approved Let’s Talk call on the installed TestFlight build over ordinary internet with Tailscale disconnected and the Mac powered off. Confirm native WebRTC, an audible Meridian reply, a confirmed close and exactly one journal entry after reopening. Record that result separately from the Debug test.

## Simulated check

Run `node --test supabase/functions/gpt-live-webrtc/handler.test.mjs` with Node 22 or later. The tests call the Edge Function handler with simulated Supabase and OpenAI HTTP responses. No credentials or network access are needed.

## One real simulator call

1. Start a disposable local Supabase instance with Xjournal’s owner-approval RPC and an existing confirmed test account on its owner allowlist. Obtain a short-lived access token by signing in to that account. Use synthetic speech.
2. After approval for a billable test, set `XJOURNAL_TALK_OPENAI_ENABLED=1` and inject a GPT-Live-enabled project key into the local server environment using your secret manager. Set `SUPABASE_URL` to the local Auth and REST gateway and supply its publishable or anon key in `SUPABASE_PUBLISHABLE_KEY` or `SUPABASE_ANON_KEY`. Run the same handler the Edge Function uses through the loopback-only Deno runner below.
3. Open `http://127.0.0.1:8787` in simulator Safari. Enter only the test account access token into the masked field, select **Start test call**, and grant microphone access. Check that a short spoken prompt produces a Meridian reply. The audio controls can start playback if Safari blocks autoplay. Select **End call** and check for **Call ended.** The page allows up to one minute of connected conversation before requesting close.

```sh
deno run --allow-env=SUPABASE_URL,SUPABASE_PUBLISHABLE_KEY,SUPABASE_ANON_KEY,OPENAI_API_KEY,XJOURNAL_TALK_OPENAI_ENABLED \
  --allow-read=scripts/gpt-live-webrtc/simulator.html \
  --allow-net=127.0.0.1,api.openai.com:443 scripts/gpt-live-webrtc/serve.ts
```

The command assumes the local Supabase URL uses `127.0.0.1`. The simulator test needs outbound WebRTC access as well as the setup request. OpenAI documents that default session setup itself can incur charges. Keep the server on loopback and stop it after the test. [OpenAI GPT-Live WebRTC guide](https://developers.openai.com/api/docs/guides/voice-webrtc) · [Supabase Edge Function authentication](https://supabase.com/docs/guides/functions/auth)
