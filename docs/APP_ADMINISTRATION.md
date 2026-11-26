# App administration

**Document purpose:** Defines the operator dashboard scope, customer/admin separation, verification and activation boundaries. [Status](STATUS.md#multi-user-account-and-operator-build) owns delivery evidence; [Supabase](SUPABASE.md#app-operator-candidate-not-deployed) owns schema relationships and RPC permissions.

The owner requested an app-level dashboard: account counts, service status, usage/cost information and user-access management, with private journals excluded. `admin/` now targets explicit operators instead of providing the original personal-account overview. One approved customer account does not grant administrator permission. The browser has only public Supabase configuration and the signed-in operator session, never an administrative provider key.

## Current candidate

The overview reports registered and approved account counts, saved Talks, held/failed analysis jobs and the latest cloud Talk save. It loads account ID/email/confirmation/creation/membership in stable pages of 50. Blocking access requires inline confirmation; it preserves account data and pauses scheduled server analysis. Allowing access does not silently resume the schedule or grant AI permission. Every data/action RPC checks the separate operator row and a live confirmed/unbanned Auth session. Losing operator authorization clears metadata; transient failures label retained same-session metadata as stale. Sign-out clears it immediately. No direct browser table queries or journal/transcript/audio/profile content are used.

Saved Talk counts are not billable calls; job states are not end-to-end health or online-phone telemetry. Actual provider usage/costs and relay/provider probes are not connected and are labelled unavailable. Invitations are not sent by this dashboard: this version manages existing Auth accounts. The approved beta path still needs server-side Auth invitations during activation. Public self-registration is the chosen launch direction, not an enabled setting or a completed account-switching feature.

## Local verification

Use only synthetic fixtures. The Browser plugin is not available in this environment; browser checks use pinned Playwright 1.65.1 with a disposable Chrome profile. Keep screenshots and dependencies under private temporary directories, outside the distributed `admin/` root.

```sh
node scripts/test_operator_dashboard.mjs
PGLITE_MODULE=/path/to/installed/pglite/dist/index.js node supabase/tests/operator_access.mjs
python3 scripts/serve_admin_fixture.py --port 8768
PLAYWRIGHT_MODULE=/path/to/installed/playwright/index.mjs node scripts/test_operator_browser.mjs
```

The SQL test creates an in-memory isolated schema with synthetic Auth/session/table stubs. It checks operator/member/anonymous separation, private-table denial, no operator journal read, bounded metadata, stale access changes and retry, removed/expired/banned sessions, and retained journal rows. This is not a live Supabase/PostgREST deployment or simultaneous-connection proof. Browser tests use the actual vendored SDK and UI against loopback synthetic Auth/RPCs, including confirm/cancel, stale requests, denied operators, sign-out during a held mutation, re-login and mobile layout. `/__magic.html`, `/__control` and `/__report` exist only in the local fixture server.

## Activation and rollback

Do not deploy this candidate as a side effect of a PR. Prepare a separately approved exact rollout: confirm the consent-aware HWMT dependency, Auth session columns and existing schema, take the existing required backup/checkpoint, validate an isolated real Auth/PostgREST instance, apply the reviewed SQL candidate, provision only the explicitly selected operator UUID, configure existing dashboard redirects/hosting and perform real member-denial/operator checks. Provision invited customer accounts through server-side Auth invitations; no secret key goes to the browser. Review host/plan suitability before exposing a public product; the old personal Hobby-hosting evidence is not commercial hosting clearance.

Safe-stop revokes the new operator RPC privileges and disables operator access. Preserve all journal/account data and blocked schedules. Restoring the prior consent function must preserve the established consent protections and must not re-enable blocked processing; prepare the exact prior definitions before approval. No rollback automatically restores a schedule, consent, deleted data or operator privileges. No operator identities, invitations, migrations, live changes, paid API calls or release installations are performed by these source changes.
