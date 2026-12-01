# PR66 final preparation checks

**Document purpose:** Records preparation after the owner approved the rollout plan and requested completion/checks before execution. This does not substitute for the plan's separate final migration, deployment, merge, budget, backup-risk, paid-test, installation or activation approvals. [Exact scope](PR66_EXECUTION_SCOPE.md); [delivery status](STATUS.md#pr66-exact-execution-scope).

## Completed locally

- Railway definition now sets each service to1CPU and536,870,912bytes (512MiB) maximum. Actual SDK3.12.0 graph assertions cover both limits. No live resource setting changed.
- Temporary maintenance bundle is prepared in `supabase/operations/pr66-maintenance`. It returns503 with `Cache-Control:no-store` and `Retry-After:300`, makes no import/network/database/provider call and does not inspect the request/body. It holds all accounts equally. It is not a separate account workflow.
- Maintenance entrypoint SHA-256: `94349788de6f151e4e64c872df82a970ed3ae7c2d5005dc85b0d0eca5601eaa8`; local handler dependency: `46d8b43b0dfbdace13feff21d090ccabd4cda33a512cd549394d8862a31d8509`. Both files belong in each deployment payload. Deploy under exactly `gpt-live-webrtc`, `organize-talk`, `journal-ai`, with entrypoint `index.ts`, files `index.ts` plus `handler.mjs`, and `verify_jwt:true`. Do not deploy to Auth, sync, HWMT or embeddings.
- Actual Deno checking discovered stale `journal-ai/index.ts` argument `openAIKey` after the handler became queue-only. Removing that ignored argument fixes the type error without changing admission or moving inference back to Edge. This changes the final function bundle hash; freeze the new bundle, not the prior candidate's.
- Deno check with the existing cached official runtime, `--no-remote`, passes maintenance plus all four Edge entrypoints. Node suite75cases:74pass/one opt-in integration skip. The first sandboxed run could not bind local sockets; the rerun with loopback access passes. Six journal-ai adapter/account/consent/compatibility cases also pass. No hosted request or OpenAI call was used.
- Independent read-only review found no confirmed blocker in the maintenance/limit/entrypoint changes; reviewer independently ran maintenance/authoring checks (2pass, SDK graph opt-in skipped). Actual SDK graph passed in the primary run. Review requires exact dependency/JWT payloads, retained previous bundles and draining already-admitted requests before claiming zero dispatch.

## Maintenance and recovery boundaries

Before deploying a maintenance response, retain the actual current three bundles/configuration in protected recovery storage and verify there is no active phone/provider call. Counts alone cannot establish that. Maintenance replacements must be verified by returned version/JWT settings and a bounded authenticated synthetic request; wait for previously admitted work to drain and reconcile unresolved attempts. A new function version or a flipped environment secret alone does not prove all warm/inflight execution stopped. No SQL window starts without this proof.

The temporary response does not cancel already-running work, preserve a synchronous HTTP response, restore a backup or prove that an uncertain provider outcome is final. Keep saved sources/receipts and unknown attempts. If cutover fails, remain in maintenance or use a reviewed compatible fix-forward, retaining the additive schema; do not blindly restore old person-specific handlers. If a call cannot be confirmed closed or existing work cannot be reconciled, stop before schema changes and report it.

## Hosted read-only checks and remaining gates

Railway connector refresh still finds only existing failed Xjournal, main source, one legacy iad replica, no shared variables/volume/staged changes. Authenticated Usage page confirms **Trial**, one-time $5 credit, zero current usage, and1GB RAM/2CPU allowance. No upgrade, billing setting, resource change or deployment was made. Trial is not ongoing production readiness. Official pricing lists $5/month Hobby minimum, $10/GB-month RAM and $20/CPU-month metered usage, plus egress. At proposed aggregate ceilings, continuously saturated CPU/RAM would be approximately $50/month before egress/tax and plan-specific billing details; this is a planning estimate, not an invoice cap. Proposed $60/month budget and Hobby upgrade are awaiting the owner's decision. [Official pricing](https://docs.railway.com/pricing/plans).

Official Railway guidance provides Service Settings → Disable for autodeploy. The connector exposes no dedicated disable action. No hold has yet been applied or verified; it is a required approved preparation action before merge. Waiting for CI is not a hold. [Official autodeploy control](https://docs.railway.com/deployments/github-autodeploys).

PR66 remains published at `0f6a6c3`, main base, open/mergeable with existing successful documentation/Vercel checks. Those results do not cover the unpublished final implementation. Vercel preview side effects remain a source-publication gate. No source push or merge was made.

No Docker/Podman/Railway CLI executable is installed here. Actual container build, image digest, live IaC diff, region/drain entitlement, credential provenance and protected ingress are unverified. A file-hash inventory alone cannot replace these. Installing tools, starting a cloud build/deployment or changing secrets is not done implicitly to close the gap.

Production recovery choice remains pending: prepare/verify a new protected recovery package and safe isolated restore, or explicitly accept the four-migration scope using the available daily point with intervening writes unprotected and no rehearsed restore. The earlier implementation waiver does not decide this live risk. No new backup/export/clone/restore or phone-data copy was made.

Before final execution approval: resolve publication/preview handling; freeze reviewed published SHA and actual function/container/plan digests; verify supported autodeploy hold, accepted budget/plan/secret destinations and maintenance/draining procedure; confirm recovery choice and idle/settled state at action time. Leave new admission off after the first backend deployment. Paid provider acceptance, phone installation and public activation stay separate.
