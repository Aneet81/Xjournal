# Gateway session access review for PR #40

**Document purpose:** Record the hosted read-only preflight and the verification and rollback plan for the proposed gateway authorization functions.

## Hosted preflight

On November 21, 2026 a read-only catalog transaction against the hosted project configured in build 49 found neither `public.journal_gateway_access()` nor `journal_private.gateway_session_access()`. The existing owner RPC and its private helper are present. The Auth catalog has the columns the candidate references in `auth.users` and `auth.sessions`. No account records or journal contents were queried. The hosted `postgres` role is a non-superuser with BYPASSRLS and can create in both schemas and read the required Auth tables. The authenticated role cannot directly read `auth.sessions`. Existing owner functions retain their execute permissions.

Hosted public-schema default privileges grant execute to `service_role` alongside the ordinary API roles. The exact candidate explicitly revokes that grant on both functions. The [SQL candidate](../server/live-gateway/sql/session_access_candidate.sql) stays outside the active migration directory while under review. Its public no-argument RPC exposes only a grant for the caller's own login. It requires a confirmed approved owner, matching Auth user and session, a live token, and an unexpired session. A ban, soft delete, missing login or invalid claim returns no grant. Expiry is the earlier of the token and session expiry. The gateway consumes the owner ID, session ID and expiry. The change adds two functions and their execute grants. It adds no tables or journal policies.

Both functions use a fixed empty search path and schema-qualified references. The public wrapper runs with definer rights so the authenticated role can invoke the wrapper while direct private-helper and Auth-table access stay denied. Production review must explicitly approve the function owners and verify that their privileges support the Auth reads. Keep the private schema outside the exposed API schemas. The gateway must deny access if the RPC is absent or returns an invalid grant.

## Hosted application and verification

The approved SQL from `0932334` was applied to hosted project `jkftnlojybmfasszikbx` as migration `20261121212210_journal_gateway_session_access`. Read-only catalog checks confirmed the intended owners, empty search paths and effective execute permissions. In rollback-only verification transactions, the authenticated role received a grant for an approved active Auth session with matching claims. Expired, mismatched, missing-session and empty claims returned no grant. A separate signed-out Data API request returned HTTP 401 with insufficient privilege.

The same owner-scoped journal existence check passed before and after the migration, with other-owner rows hidden. No journal contents, tokens or account identifiers were emitted. The approved-session test set claims inside the database transaction. That database check made no OpenAI request and took no device action. The later native Debug probe reused the existing iPhone session and passed authenticated HTTPS gateway verification with OpenAI disabled. See [Status](STATUS.md#private-gpt-live-webrtc).

## Local verification

On November 21, 2026 the candidate passed the disposable gateway suite with a fresh PostgreSQL target, real GoTrue and PostgREST, and synthetic identities. An approved active login received its own grant. Signed-out, unapproved, expired-token, expired-session, cross-owner and missing or malformed session claims were denied. Tests also covered refresh, logout, different-login fencing, ban and soft delete. The public and private function grants and limited client access passed. The hardened candidate also passed a fresh run with hosted-style default function grants. Its SHA-256 is `f62e5eb42506023af8cad3515e3fd1ff4281d9bce91fb0e0af0be30d1669a2f1`. The provider was mocked and the owned services stopped at the end of both runs.

## Verify after a separately approved apply

1. Record the exact SQL hash, catalog preflight, selected owners and intended grants. Repeat the preflight immediately before any apply. If either function has appeared, stop and reconcile its definition and grants before proceeding.
2. Use the [disposable SQL/Auth gate](../server/live-gateway/tests/README.md) for lifecycle tests, keeping the provider mocked. Verify an approved, confirmed account gets only its own session grant and the earlier expiry. Test signed-out, unapproved, deleted, banned, expired and mismatched-session cases. Verify refresh of the same login works and a different login cannot renew the old lease. Test sign-out and in-flight result withholding.
3. On the approved target, verify both definitions and owners, the empty search paths, and effective privileges. Among the Data API roles, only authenticated should execute the public wrapper. Check anon and service_role are denied. Neither client role should execute the private helper or gain direct access to Auth sessions. With provider requests disabled, check an approved active session and verify signed-out and existing unapproved credentials are denied. For existing journal access, use the normal owner-scoped read path to inspect status or metadata without copying journal contents. Use an independently authorized test session that leaves the iPhone sign-in alone. Keep account mutation tests disposable. Record status and grant shape without logging tokens, user identifiers or journal data.

## Rollback

Stop gateway admission and drain the local service before rollback. Confirm the catalog still matches the reviewed functions, then in a transaction revoke authenticated execute on the public wrapper, drop the public wrapper, and drop the private helper, in that order and without CASCADE. Requery the catalog and verify the gateway denies admission. Verify the original owner RPC and journal access remain available. Take no action against Auth sessions, accounts or journal data. Dropping these functions requires its own production authorization.

## Physical iPhone network preflight

The Mac validated the temporary certificate against its dedicated local CA and received HTTP 200 from mock routes for both WebRTC setup and the AI gateway. The mock server rejects provider setup requests and contains no provider code. Build 49 remained installed. iPhone trust and reachability are unverified. The local CA requires a separate device trust action before the physical iPhone can complete a trusted HTTPS request. This check does not establish gateway authentication or provider connectivity.


## Trusted HTTPS without a temporary CA

Prefer Tailscale Serve on a private two-device tailnet. A loopback reverse proxy can route both health paths under the same Mac tailnet hostname. Serve presents a publicly trusted Let's Encrypt certificate, and the requests stay within the tailnet. Restrict access to the test devices and use Serve. The eligible Personal plan adds no hosting bill. Both devices need to join the tailnet and the iPhone must run the Tailscale client. This adds a VPN configuration and a coordination-service dependency. The certificate hostname is public in certificate transparency, so choose a neutral device and tailnet name. [Serve](https://tailscale.com/docs/features/tailscale-serve) · [HTTPS certificate privacy](https://tailscale.com/docs/how-to/set-up-https-certificates) · [Personal plan](https://tailscale.com/docs/account/manage-plans/free-plans-discounts)

If the owner controls a domain and local DNS, use Let's Encrypt DNS-01 for a dedicated hostname and resolve it privately to the Mac on the LAN. This keeps the listeners private and avoids a phone VPN app. It requires control of public DNS for certificate issuance, private DNS for the phone, and certificate renewal. An existing domain avoids a new purchase. [DNS-01 challenge](https://letsencrypt.org/docs/challenge-types/)

Before a Debug install, confirm both mock URLs return 200 from physical iPhone Safari over the trusted hostname, then confirm that the separately authorized hosted RPC change and approved-owner gateway checks pass with provider requests disabled. Configure the Debug build to use the existing hosted Supabase account, the trusted gateway URL, and the Debug Xcode Run scheme's WebRTC setup URL. Check app identity, signing and device idle state before updating in place. For the later approved call, check that Let's Talk shows the WebRTC listening state, Meridian replies audibly, and ending the call produces one entry that remains after relaunch. Neither network option was enabled as part of this review.
