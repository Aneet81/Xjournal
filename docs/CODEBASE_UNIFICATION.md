# Codebase unification

**Document purpose:** Records the approved implementation scope, retained-data compatibility and rollout order for one shared SELF TALK implementation. [Status](STATUS.md#codebase-unification) owns delivery and test evidence.

## Approved outcome and boundaries

All accounts use the same maintained workflows. Remove owner/test/daily modes, hosted-test markers, personal provider-key access, unused screens/clients and fake results inside ordinary services. Preserve working features, stored data, per-user isolation, consent choices, source attribution, original wording, retry/recovery and the existing GPT voice. Roles and a new permissions system are deferred.

This is one existing app/project with the existing runtime and service boundaries. Signup work is reused from `codex/verified-email-enrollment` / PR #59; the unification PR depends on that branch, without merging either PR into main. Separate administration and journal-file import work is not silently incorporated. A temporary drain of saved jobs and a transport compatibility adapter preserve existing data/capabilities; neither is an account-specific product implementation.

## Implemented source

- One session organizer in `JournalOrganizationService`, shared with typed admission. Recording filenames identify recovery evidence only; they no longer choose organizers.
- One server Talk setup and one organizer handler. No owner UUID restriction, one-test permit, daily quota or timed test cutoff selects execution. Durable setup claims and completed organizer results still prevent replay/duplicate dispatch.
- One server text transport, `journal-ai`, with the same operation contract used by the retained Node adapter. Deployed URL/schema variants remain compatibility inputs to the same authenticated, lease-coordinated handler; the app has no legacy organization writer. Every build uses account JWTs and server-held provider keys; there is no personal Debug fallback or key-entry screen.
- One account/session/exact-consent admission helper across Edge and Node, including renewal. Consent replacement, expiry, sign-out and late responses remain fenced.
- New analysis belongs to the existing server worker. `HWMTAnalysis` only drains frozen enrolled sources, pending continuations and explicit retained replacements. Superseded private audit jobs remain local and survive cloud refresh without entering uploads.
- Unused carousel/dictation, whole-day recorder/review and manual-analysis screens and exclusive clients are removed. Shared audio conversion/segment helpers and all stored models remain. Startup no longer executes private archive imports, historical transfer/repair, existing-day enrollment, key provisioning or one-off probes.
- UI fixtures live in `Development`; injected responses pass through the ordinary organizer admission. Initial store opening and Retry share one factory. Invalid fixture IDs fail closed; the unit scheme explicitly isolates its app host.

## Retained-analysis transition

The additive migration introduces an account-owned pending-handover marker on the existing settings row. Preparation records the accepted combined consent while leaving scheduled processing paused and unmanaged. The existing local consent/upload decision becomes active only after this server acknowledgment. The UI reports recovery as pending rather than claiming scheduled analysis is running.

The drainer considers only already-enrolled/session-linked source IDs. It retains short cohorts waiting for day-end, validates active source hashes (including equal-length corrections), and preserves manual review/replacement history. Superseded held jobs are audit records, not perpetual blockers. Unknown/missing/corrected evidence stays held.

Completion requires no unfinished cohort, exact snapshot backup receipts, unchanged account/consent, and a validated owner/session/day/revision manifest. Local analysis admission freezes across the completion request; after an uncertain acknowledgment it remains denied until a fresh server read settles ownership. The server validates global and per-day source coverage, locks matching source/finding rows and adopts consumed sources into completed backend jobs without rewriting findings or journals. Subsequent Talk/typed sources therefore enter the existing worker without `local_handover_required` or reanalyzing the adopted cohort.

Stop AI remains possible and idempotent throughout preparation/completion. Completion uses the original consent ID; withdrawal/regrant cannot complete an old handover. Compatible local private prompt/audit snapshots are retained across subsequent cloud refresh and excluded from cloud payloads.

## Organizer retry transition

The existing attempt row gains a retryable marker. A definite provider rejection or fully received invalid/incomplete result can mark only its own still-pending claim retryable. The next reservation rotates the claim; old completions cannot overwrite it. Completed results remain reusable. Provider transport/body-read uncertainty retains the original reservation rather than automatically repeating paid work. Cleanup of a rejected response is best-effort and cannot suppress durable failure marking. No receipt, source, journal or completed result is deleted.

## Delivery sequence and rollback

Use the [PR66 rollout and recovery plan](PR66_ROLLOUT_PLAN.md) for the exact current order, supervision/long-text prerequisites, backup evidence, abort conditions and approval manifest. The sequence below summarizes the boundaries; it is not permission to deploy.

1. Verify the PR #59 dependency and current hosted migration identities. Do not replay an already-applied signup or Talk schema.
2. Review the additive recovery migration and backup/rollback against the actual hosted definitions. Local harnesses include both the tracked chain and the separately deployed source/fairness worker definitions.
3. Obtain separate explicit approval for that migration and for the concrete function/relay deployment. Deploy compatible server source before installing a client that requires `journal-ai`.
4. Verify authenticated cross-account isolation, consent/expiry, exact source adoption, replay and failed-request recovery with synthetic data under separately approved paid limits where needed.
5. Prepare the existing app identity in place, pass the Release resource gate, give advance installation notice and combine necessary physical acceptance into one focused test. Preserve current owner acceptance as historical evidence; local tests do not establish phone/audio behavior.

Rollback stops new AI/scheduling while retaining the additive RPCs/metadata required by pending handovers and existing source/result/receipt records. Never drop a pending transition, downgrade stored transcripts, delete journals/audio, reset an installation or create a new project as a rollback shortcut. The older transport remains available until an equivalent microphone-recovery implementation is verified.

## Expanded dependency audit

The owner clarified that this includes runtime independence from the owner’s account/phone/Mac/private network, not only removal of mode selectors. [End-to-end audit and unresolved gates](UNIFICATION_AUDIT.md) records the reachable workflow traces, live source/SQL comparison, unfinished branch review, provider/project preservation, request-coordination repair and release configuration preflight. Both additive unification migrations and compatible server rollout require separate approval. Default artifact verification now requires canonical shared public service configuration; synthetic CI explicitly uses `--privacy-only` and does not certify distribution.

## Documentation review

Reviewed connected Requirements, Architecture, Decisions, Status, Verification, AI-sharing consent/usage, credential routing, session capture, organization recovery, backend HWMT, privacy/backup and release-resource contracts. Source behavior and delivery evidence are kept separate. Old dated build/test observations are historical; they do not grant production deployment, migration, merge or installation approval.

## Shared service continuation

The source now routes current and retained text endpoints into one durable queue, and WebRTC setup into the shared managed supervisor with independent watchdog. [Contracts, privacy/deletion boundaries, shutdown and recovery limits](DURABLE_JOURNAL_SERVICES.md). This changes neither GPT voice nor journal/receipt application. [Delivery and acceptance](STATUS.md#shared-call-supervision-and-durable-requests) remain separate from implementation.
