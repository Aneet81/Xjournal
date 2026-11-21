# Gateway session access review for PR #40

**Document purpose:** Record the hosted read-only preflight and the verification and rollback plan for the proposed gateway authorization functions.

## Hosted preflight

On November 21, 2026 a read-only catalog transaction against the hosted project configured in build 49 found neither `public.journal_gateway_access()` nor `journal_private.gateway_session_access()`. The existing owner RPC and its private helper are present. The Auth catalog has the columns the candidate references in `auth.users` and `auth.sessions`. No account records or journal contents were queried.

The [SQL candidate](../server/live-gateway/sql/session_access_candidate.sql) stays outside the active migration directory while under review. Its public no-argument RPC exposes only a grant for the caller's own login. It requires a confirmed approved owner, matching Auth user and session, a live token, and an unexpired session. A ban, soft delete, missing login or invalid claim returns no grant. Expiry is the earlier of the token and session expiry. The gateway consumes the owner ID, session ID and expiry. The change adds two functions and their execute grants. It adds no tables or journal policies.

Both functions use a fixed empty search path and schema-qualified references. The public wrapper runs with definer rights so the authenticated role can invoke the wrapper while direct private-helper and Auth-table access stay denied. Production review must explicitly approve the function owners and verify that their privileges support the Auth reads. Keep the private schema outside the exposed API schemas. The gateway must deny access if the RPC is absent or returns an invalid grant.

## Verify after a separately approved apply

1. Record the exact SQL hash, catalog preflight, selected owners and intended grants. Repeat the preflight immediately before any apply. If either function has appeared, stop and reconcile its definition and grants before proceeding.
2. Use the [disposable SQL/Auth gate](../server/live-gateway/tests/README.md) for lifecycle tests, keeping the provider mocked. Verify an approved, confirmed account gets only its own session grant and the earlier expiry. Test signed-out, unapproved, deleted, banned, expired and mismatched-session cases. Verify refresh of the same login works and a different login cannot renew the old lease. Test sign-out and in-flight result withholding.
3. On the approved target, verify both definitions and owners, the empty search paths, and effective privileges. Only the authenticated Data API role should have execute access among client roles on the public wrapper. Neither client role should execute the private helper or gain direct access to Auth sessions. Exercise the approved owner using its normal signed-in access token against the RPC, and check signed-out and existing unapproved credentials where available. Keep account mutation tests disposable. Record status and grant shape without logging tokens, user identifiers or journal data.

## Rollback

Stop gateway admission and drain the local service before rollback. Confirm the catalog still matches the reviewed functions, then in a transaction revoke authenticated execute on the public wrapper, drop the public wrapper, and drop the private helper, in that order and without CASCADE. Requery the catalog and verify the gateway denies admission. Verify the original owner RPC and journal access remain available. Take no action against Auth sessions, accounts or journal data. Dropping these functions requires its own production authorization.

## Physical iPhone network preflight

The Mac validated the temporary certificate against its dedicated local CA and received HTTP 200 from mock routes for both WebRTC setup and the AI gateway. The mock server rejects provider setup requests and contains no provider code. Build 49 remained installed. iPhone trust and reachability are unverified. The local CA requires a separate device trust action before the physical iPhone can complete a trusted HTTPS request. This check does not establish gateway authentication or provider connectivity.
