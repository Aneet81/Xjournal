# Journal GPT-Live relay — isolated candidate

This is a localhost-tested server candidate, **not deployed, enabled in the iPhone, or ready for public traffic**. The iPhone's existing direct-key paths are unchanged. See [credential checkpoint](../../docs/OPENAI_CREDENTIAL_CHECKPOINT.md) for all remaining routes and gates.

`npm ci --ignore-scripts` then `npm test` runs real local WebSocket pairs with synthetic Auth/provider fixtures. Tests never load a real OpenAI key or contact OpenAI/Supabase. Node >=22, pinned `ws` 8.22.2 and lockfile; no install scripts.

`start.mjs` refuses to start unless `LIVE_GATEWAY_ENABLED=1`. It expects server-provided `OPENAI_API_KEY`, `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`; no `.env` loader, key creation or rotation is included. Default bind is loopback, port 8787. Do not point a phone at it or expose it publicly before the gates below. No deployment manifest or Vercel project is added.

## Implemented contract

- Native clients would send a current Supabase session JWT in the WebSocket Authorization header to `/v1/live/sessions`, never in a URL. Browser Origin requests, alternate routes and query strings are rejected.
- Server authenticates with Supabase `/auth/v1/user`, requires confirmed email, then checks the **existing owner-only** `is_journal_owner` RPC under that JWT. No service-role key, user-selected owner ID, user_metadata authorization, RLS change or new public-account access.
- Only after authentication opens the fixed `wss://api.openai.com/v1/live/sessions` upstream using the server project key. JWT and request headers never pass upstream; provider key never passes to the phone.
- First message must be the current app's `session.start`: gpt-live-1, store:false, client delegation, PCM 24 kHz and meridian voice. Current audio/guide/context/close event types are allowlisted; original permitted message bytes, caption IDs, natural repetitions, output audio, final captions and usage pass unchanged. No automatic retry/reconnect or silent Live-session recreation.
- No transcript/audio, token, email or key is logged or persisted. Content exists transiently in relay memory. No conversation storage or organization logic moves here.
- Five-second Auth/provider handshake deadline, 16 pending handshakes, 16 reserved/active owner slots and one connection per owner **per process**, 1 MiB incoming payload and 4 MiB outbound buffered-byte guard. Slow/invalid connections close rather than dropping audio or inventing successful completion. These are prototype resource guards, not a deployed user spending policy.

## Still required before release

Independent security review; real authenticated hosted checks; durable/distributed admission, rate/cost controls, session lease/revocation policy and owner account lifecycle; ping/liveness and graceful rolling-deploy/drain behavior; production TLS/proxy header/log redaction; appropriate host/region/privacy disclosures and latency/load acceptance. In-memory owner limits do not coordinate replicas. Authentication is checked at connection admission only; an existing connection is not yet forcibly invalidated by later account logout/revocation. The prototype must not be exposed publicly in this state.

A production host must keep long Live sessions alive; ordinary short-lived functions do not transparently resume a primary Live WebSocket. Host/provider restarts or broken sockets become interrupted sessions handled by the phone's existing capture/recovery, **not** lossless session resumption. Key migration, every native HTTP operation, no-direct-key public build policy, account context checks and failure UX remain separate implementation gates. Keep the existing HWMT service private and unchanged.
