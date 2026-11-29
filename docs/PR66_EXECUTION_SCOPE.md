# PR66 exact rollout scope

**Document purpose:** Concrete proposed operations, checks and approval boundaries. Prepared November29,2026 (New York). Nothing here executes or authorizes a deployment. [Status](STATUS.md#railway-and-selected-voice-policy) owns delivery; [rollout and recovery design](PR66_ROLLOUT_PLAN.md) supplies the detailed contracts.

## Frozen source and live baseline

Implementation candidate is local `76cd3d7`, with documentation through local `912d9b3c41ae579f24a1732c499d34be7d071c69`. This scope adds documentation only. Published PR66 is still `0f6a6c3b0880b99e54c6d786abfc282a0a4f594a`, targeting main `7b6d10ff27c402eaaf3f912d62b82d176752948c`. Publishing the local candidate and final independent review/CI must precede merge approval for that exact published head. Do not deploy the older published candidate by mistake.

PR59 is closed without merge, with its signup ancestry/core preserved in PR66. PR65 uploader and PR50 administration stay open and outside this rollout. No account-role redesign, helper rename, permit-table deletion, archive/data retirement or historical AI catch-up is included.

Read-only live refresh confirms:

- Supabase `jkftnlojybmfasszikbx`, us-east-1: none of the four migrations below applied; `journal-work` absent. Existing `gpt-live-webrtc`21, `organize-talk`19, `journal-ai`2 remain active with JWT checking. `hwmt-runner`23 and `journal-embedding`1 remain active.
- Cron1 `journal-hwmt-runner` and cron2 `journal-embedding-runner` run every minute. Current observed unsettled voice reservations, unexpired text leases and pending organizer results each count zero. These counts are a snapshot, not proof that a phone/provider has no active call.
- Railway project `mellow-enjoyment` (`7fd2f655-f144-443d-aa70-26a8e6ee384f`), production environment `1af6f522-2737-4d4c-9899-f118af73bdd3`: existing Xjournal `f0992745-1057-4c11-ac4d-662500435fdd`, main autodeploy, only deployment `66d0b09f-a740-4bc5-a94d-d333c0d7886a` failed root Railpack detection before runtime. No variables, domains, volumes or staged changes observed.

## Exact intended changes

### Database: four files, in this order

Apply only the following reviewed files, once, to the existing Supabase project. Do not run a blanket migration push: signup is already applied and embedding has a different deployed timestamp.

| File in supabase/migrations | Purpose | SHA-256 |
| --- | --- | --- |
| `20261128233754_unified_workflow_recovery.sql` | Preserve pending local recovery, adopt existing completed work and fence known-safe retries | `db2d530c5abf1646d4bfa140954eec72d4c76290d7290087cc466d98d871f06e` |
| `20261129002920_shared_text_request_admission.sql` | Shared consent/session-bound text admission, retaining existing leases | `e1c678a06a24a2bb229442acc34312d38e61bd663bc0806c7dc7418cca7a624a` |
| `20261129014040_durable_journal_services.sql` | Private durable work queue, call/controller records and service authority; new admission defaults OFF | `39370f14791a785f4194397ebd4518ae0fb3f67b3a674590870e36c763094b42` |
| `20261129173708_shared_voice_allowances.sql` | Enforce600 seconds/account and18,000 shared per UTC day, reservations/deadlines/settlement and uncertain-usage holds | `ba29e43ce9749f9d3934f45fd70842224ef335f04f79ba3fc85291ac89d78d24` |

No journal text rewrite, receipt deletion, consent regrant, account switch or down-migration is included. Preserve both existing cron IDs/schedules and worker bundles; do not pause them by default. Stop if dependency/lock preflight shows they require a pause; a concrete pause/resume change must then be added to the approved manifest. Existing scheduled work may continue to incur its ordinary costs; this is not new test authorization.

### Railway: same package, two responsibilities

Retain existing Xjournal as supervisor plus long-request worker in `us-east4-eqdc4a`; add **Xjournal Watchdog** in `us-west2`, one replica each. Both build the same source using root context, `server/live-gateway/Dockerfile`, and run `node journal-service-start.mjs`. Keep always awake, restart-on-failure10, zero overlap,900-second drain, `/healthz`60-second startup check. Shared state is Supabase PostgreSQL; no SQLite relay, Railway database or volume is part of this route. A restart can interrupt a call: close its existing provider session, retain uncertain outcomes and never recreate paid work automatically.

Use [the prepared IaC](../.railway/railway.ts), pinned SDK3.12.0. A live plan must bind the existing service rather than replace it and show no other deletion/replacement. A whole-project plan can delete omitted resources; stop on any unexpected resource or drift. Source is main with checks required, but automatic execution must be held until separately authorized.

Initial resource ceiling is1vCPU/512MiB per service, now encoded and checked using the pinned SDK graph; actual image/load behavior is unproven. No plan upgrade or paid deployment is approved. Authenticated Railway Usage readback confirms Trial with $5 credit/zero usage; ongoing paid plan and spending budget decisions remain pending. A proposed Hobby upgrade and $60/month operating budget require explicit approval. Resource ceilings alone do not cap the invoice. Region availability and900-second drain entitlement must be verified; no silent fallback to the same failure domain or shorter drain.

Provision a generated Railway HTTPS domain for the primary only. Edge reaches it through `JOURNAL_SUPERVISOR_URL`; private Railway DNS is insufficient. Watchdog has no public setup domain. `/setup` and `/ready` require the shared secret; public `/healthz` exposes only health. Configure shared Railway variables `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `OPENAI_API_KEY`, `JOURNAL_SERVICE_SECRET`; preserve the existing product OpenAI project ID. Store the matching secret/HTTPS origin in Supabase Edge secrets. No values in Git, reports or logs. Verify credential provenance and access to the approved product project; do not substitute a personal/local key, rotate a key or create a new provider project. Generate the service secret only after secret-provisioning approval.

### Backend functions: exactly four

Deploy `journal-work` (new), `gpt-live-webrtc`, `organize-talk`, `journal-ai` from the frozen candidate, with their transitive shared imports and JWT verification enabled. The three existing function URLs remain compatible entry points; work uses the same durable queue/supervisor for every account. Leave `hwmt-runner`23, `journal-embedding`1, signup/Auth/SMTP settings and dashboard authorization unchanged. Preserve the GPT voice and direct phone-to-provider media.

After migration/deployment, keep `journal_private.service_control.allow_new=false`. Do not enable paid dispatch merely to make a readiness check pass. Readiness/health is not evidence that a provider call, allowance cutoff or long request works live.

## Ordered checks and hard stops

1. **Source publication, separately approved.** Task-branch push triggers an existing Vercel preview; explicitly approve that side effect or hold previews first. Publish the tested local candidate to PR66, obtain independent review and required CI. No force push. Refresh main and freeze final published SHA and bundle/image digests. Any source change affecting behavior invalidates the corresponding review/hash scope.
2. **Prevent accidental Railway deployment before merge.** Hold/disconnect main autodeploy and verify the hold through the actual dashboard/API. The current connector has no dedicated disconnect tool; do not guess a mutation or assume waiting for checks disables deployment. If no supported method is available, stop before merge and request the specific manual step. Merge is its own explicit approval after the final head is reviewable. Reconnecting a source can immediately build: it belongs to deployment approval.
3. **Recovery decision before live changes.** Prior Dashboard evidence lists completed daily physical points, newest November29 08:39:33UTC/03:39:33EST; PITR is off. Refresh this metadata at action time. No new protected export or rehearsed restore exists. The owner's waiver permits continued implementation; it does not automatically waive production migration risk. Either approve a fresh protected recovery/rehearsal package, or explicitly accept this exact live scope using the available daily point and the unprotected intervening writes. No phone-to-Mac copy. A restore over production is excluded.
4. **Maintenance before SQL.** Confirm no active phone/provider call and no unsettled or uncertain work. Hold new setup/text/organization uniformly, while preserving local saving/read access and recovery. A reviewed, locally tested maintenance bundle is now prepared at `supabase/operations/pr66-maintenance` (see [preparation evidence](PR66_PREPARATION_CHECKS.md)); its actual deployment and draining proof remain required: a secret change alone is not proof that old warm Edge instances stopped admitting work. Do not start the SQL window until the hold's zero-dispatch behavior is demonstrated. User-visible consequence: new AI work is temporarily unavailable; this is not a seamless cutover.
5. **Apply four approved SQL files.** Recheck hashes/history/dependencies and metadata baseline; stop on drift. Apply sequentially and record each success before the next. Verify private grants/RLS, owner relationships, preserved records/receipts, unchanged consent and `allow_new=false`. Do not retry a partly committed file blindly. A failed file leaves the preceding additive changes retained under maintenance.
6. **Deploy approved Railway plan and four functions.** First successfully build/test the container and freeze its digest; Docker is unavailable locally, so this gate remains open. Check plan for the exact services/regions/limits/secrets/domain above. Deploy both with database admission off, then the four Edge bundles. Verify actual regions, independent fresh heartbeats, metadata-only health, unauthorized private endpoint denial, authenticated admission-off denial, drain/restart recovery and secret/content-free logs. No paid model request or account creation in this stage.
7. **Stop and report backend readiness.** Record migration history, function versions/digests, image digests, service IDs/regions, endpoint and sanitized check results. New admission remains OFF; do not describe this as a working public rollout. If the change window cannot finish, retain uniform maintenance and report the outage rather than restoring person-specific old handlers.
8. **Later, separately approved acceptance and activation.** Present synthetic accounts, a priced OpenAI test ceiling and a bounded common admission window. Prove two-account privacy/consent, real call arm/End/final usage, allowance deadline/shared exhaustion, primary loss/watchdog takeover, uncertain-outcome holds, response exceeding150seconds and reopen without a second paid request, plus installed-old-client compatibility. No owner bypass. Before public activation, operational monitoring/alerts and a reachable recovery operator must be verified. Installation and one combined Mac-off/locked-phone/offline/save/reopen acceptance remain separate approvals; scan the final signed/exported artifact under the existing identity. Public enablement needs its own explicit approval after those results.

## Recovery without deleting data

On a failure: hold admission, retain the queue, reservations, call records, consent, source revisions, receipts and local outboxes. For known calls, use the healthy controller/watchdog to request closure and require provider acknowledgment; disconnection is not proof of final billing. Keep unknown paid work held. Use the approved maintenance bundle or a reviewed compatible fix-forward; never blindly redeploy the old owner/test handlers or drop the new schema. There is no guaranteed zero-downtime binary rollback.

If records appear damaged: stop affected writes, preserve subsequent writes/evidence, then seek separate approval to restore the selected daily point into an isolated private destination and reconcile stable keys/revisions/relationships before selective recovery. A physical clone can immediately start copied external jobs; isolation must be established before startup, or use a controlled logical restore. Full production restore, permanent deletion, key rotation and phone reset are excluded. [Detailed recovery constraints](PR66_READINESS_REVIEW.md#backup-scope-and-exact-recovery-sequence).

## What is proven and what still blocks execution approval

Local recorded evidence:73 Node passes with one opt-in skip, actual pinned Railway SDK graph checks, real disposable PostgreSQL allowance/lifecycle/privacy/concurrency checks. Native775-case evidence belongs to the earlier recorded head; no new Swift behavior was changed in the latest Node/SQL work. These are not Railway/image/provider/phone results.

This document is reviewable scope, **not an executable-ready manifest**: publication/preview handling, final published review/CI, autodeploy hold, accepted resource/budget configuration, secure credential provenance, container build, deployed maintenance hold/draining proof and the production recovery decision remain gates. No cloud service, schema, installed build or paid acceptance result changed during planning. Ask approval per category; do not interpret approval to finish these prerequisites as approval to migrate/deploy/merge/install. Once the missing artifacts/choices are fixed, present their immutable hashes and actual cost scope for final live execution approval.

Official references: [Railway autodeploy controls](https://docs.railway.com/deployments/github-autodeploys), [Railway pricing](https://docs.railway.com/pricing/plans), [IaC](https://docs.railway.com/infrastructure-as-code), [Supabase backups](https://supabase.com/docs/guides/platform/backups). These explain platform behavior; they do not establish this account's entitlements or runtime acceptance.

Independent read-only review compared this scope with the current source/configuration and found no confirmed ordering/safety blocker. Its function-list wording correction is applied. This is plan review, not review of a live plan/image or acceptance of unresolved prerequisites. Connected documentation reviewed: rollout/recovery plan, Railway preparation, Status, Verification and unified consent; only the first three needed current planning/closure updates. Documentation checker reports85 files/879 local links/zero errors.
