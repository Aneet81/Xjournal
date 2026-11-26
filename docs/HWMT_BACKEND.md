# Scheduled backend HWMT

**Document purpose:** Explains the scheduled backend HWMT worker, tables, ownership handover, and deployment/pause procedure. It separates the recorded baseline deployment from newer undeployed readiness and consent changes.

## Current stage

PR53 changes only native travel reporting; its checked-in backend retains the main baseline. Production has independently advanced to worker22 through [PR55](https://github.com/Aneet81/Xjournal/pull/55), with fair scheduling and checkpointed linked oversized input. That backend source is not folded into PR53. Earlier locked-phone typed/Talk tests passed; the original-source stage and [travel status](STATUS.md#hwmt-branch-refresh) retain separate delivery/acceptance evidence. No new deployment accompanies this refresh.

The combined native approval preserves an existing selected schedule; a new choice defaults to 23:59 in the user’s current time zone. [Approval contract](UNIFIED_APPROVAL.md).

## Full prompt and original sources

Normal-sized live input uses one Responses call; independent PR55 adds one call per linked piece for oversized days. The original-source request contains the complete owner guide in `prompt.mjs` plus evidence/output safeguards in `instructions`; unchanged typed Journal additions and finalized speaker-labelled Talk scripts in `input`. Metadata and source IDs surround original text without rewriting it. Assistant dialogue is context only. Health, Wealth, Mood and Time remain the four areas; optional Connection adds one short linking paragraph per analysis, with the latest active paragraph displayed. Unsupported areas remain empty. HWMT evidence is still original user text: the response selects only a real user source reference from the strict schema, and the server copies that passage unchanged into the stored evidence. The model does not retype supporting quotes. Unknown/assistant sources and nonmatching legacy quotes remain rejected. This is separate from journal sentence organization.

Original typed Journal additions are saved with their organization job, backed up in `journal_entries.payload.typedSources`, and restored unchanged. Explicit yesterday Save captures its persisted snapshot once per saved version. Other manual-field entries are not independently enrolled as typed Journal sources. Old organized journals cannot prove original input and are not silently backfilled. The client must be updated before the backend emits Connection; older clients cannot validate that result kind. The phone-only legacy HWMT request retains its existing four-area schema/prompt.

The reviewed candidate `supabase/operations/hwmt_original_sources.sql` extends the actual hosted privacy baseline, checks its function fingerprints, preserves consent/deletion/source-revision guards, and adds only typed-source receipts to existing jobs. It remains outside automatic migrations and was applied through the reviewed deployment; do not reapply or deploy it to a baseline that fails preflight. Sources are immutable, ordered additions; new additions after a lease are processed later. Existing Talk-only fingerprints remain unchanged. Source/finding changes still hold unsafe results instead of overwriting them.

## Runtime and user control

Settings → AI usage has a daily local-clock picker, server-enable toggle and explicit Save schedule. Saving keeps the existing configured word threshold (default 1,200). After handover, the backend checks cloud-saved ended/interrupted schema-4 sessions and, after the candidate cutover, original typed Journal additions every minute. It analyzes after End when enough user words accumulate, or at the chosen clock time for a shorter remainder. Assistant words provide dialogue context only. The stored IANA time zone determines the clock/DST conversion; the client reports travel automatically without changing the chosen clock time. The pinned journal date is unchanged. Late uploads and missed runs catch up on later ticks. Sessions still marked capturing are held.

A minute scheduler starts work near the selected time; network/provider latency affects completion. The phone need not be open. Data that has not reached Supabase cannot be analyzed remotely. The worker cannot know about an offline active conversation not yet represented in cloud. No reminder or notification is created. The existing 1,200-word floor is unchanged; backend ICU word segmentation and Foundation enumeration can differ for some languages.

The new route is prospective from the activation day, not a paid historical sweep. It uses the canonical cloud session script and its recovery offset; no new caption/word rows are created. Capacity over 380,000 serialized bytes is visibly held rather than truncated; linked-capacity splitting is not yet implemented in this backend. The current phone-only runner retains its existing linked-batch behavior until backend handover. Existing locally analyzed/pending/review days are held for deliberate handover instead of being analyzed twice.

## Storage and relationships

| Object | Purpose/key | Real parents and access | Retry/deletion |
| --- | --- | --- | --- |
| `hwmt_backend_settings` | One schedule per `user_id`; clock minute, zone, enabled, threshold, activation day, managed state | Auth owner FK; owner RLS; input validation trigger; first day immutable after client activation | Save is upsert; pausing preserves ownership/results. No automatic deletion. |
| `hwmt_backend_jobs` | One deterministic 64-character ID per owner/day/source revision set; lease, attempts, state/error | Auth owner and owner/day journal FKs; owner SELECT only; service worker writes | Three-minute lease; next-tick recheck for ordinary clock/threshold waiting, five-minute backoff for failures; at most five failed attempts; ordinary below-threshold waits do not consume retry allowance. No automatic deletion. |
| `hwmt_backend_sources` | `(owner,job,session)`; source revision only | Composite FKs to job and canonical session; owner SELECT only; service worker writes | Preserves source links/audit; no transcript duplicate, automatic deletion or cascade. |

New jobs are real children of the existing journal day. The job-to-session junction represents many sessions per analysis. The findings batch ID ↔ job ID and evidence-range references inside JSON are application-maintained links, not SQL foreign keys; existing historical batches need not correspond to a backend job. The daily findings payload remains the existing native version-1 HWMT format, with immutable append-only batches and user evidence. Findings are saved with source/finding revision checks in the same transaction as job completion. Old raw/cloud tables remain retired. Account/data deletion must handle these new children before their parents; this task deletes nothing.

`claim_hwmt_backend` and `finish_hwmt_backend` are security-invoker service-role-only RPCs. The owner-facing schedule RPC uses owner Auth/RLS. The worker endpoint accepts only POST with a separate random server secret, never a client-selected owner/prompt/URL. Cron reads that secret from Vault; the same value is an Edge secret. OpenAI credentials stay in Edge secrets, not Vault or the mobile app for backend execution. pg_net's outgoing request queue temporarily contains the runner header; operator database access can see it. Secret management and logs remain private. No request/response text is logged by the worker.

## Cutover and phone results

A managed owner never silently falls back to the local paid runner, including pause, offline use and relaunch. Before any new native request, the app verifies/caches backend ownership. Existing pending local work prevents the affected current-day switch. New findings are read through owner Auth, validated with `HWMT.validateBackup`, committed locally, and assigned the matching server receipt digest. Managed-day findings are excluded from phone backup uploads; a server trigger also rejects old authenticated-client overwrites. This protects persisted results. An old installed binary may still make a redundant provider request before its write is rejected; coordinated device cutover is necessary to avoid that charge.

The app displays backend holds/failures in Settings and polls for results during its normal sync loop. Canonical findings also remain available through existing cloud date retrieval. The phone's usage ledger does not include server API usage; job attempts and OpenAI's dashboard are the available accounting. Lost responses/worker crashes can require another paid request; result persistence is idempotent, provider billing is not guaranteed exactly once.

## Deployment and pause

1. Complete the isolated migration/REST/worker/native gates. Preserve current migration/data fingerprints and reviewed rollback/pause procedure.
2. Apply `20261109033155_scheduled_backend_hwmt.sql` after the production change gate. Existing data is not rewritten; no owner is activated by migration.
3. Sign into the existing Supabase CLI account. `supabase/operations/configure_hwmt_secrets.py` uses the approved ignored env file, refuses implicit rotation of an existing runner secret, and uses private temporary files. Do not paste secrets into command arguments. Verify only names/presence.
4. Deploy `hwmt-runner` with JWT gateway verification disabled **and its own required secret check enabled**. Gateway public/publishable keys are insufficient to invoke work. Confirm unauthorized calls fail; use synthetic hosted work before activation.
5. Review and execute `supabase/operations/enable_hwmt_cron.sql` to enable pg_cron/pg_net and one named minute job. No paid plan/add-on has been requested. Check actual project quotas/availability before claiming production readiness.
6. Install a verified signed client after the [device-update coverage/risk preflight](DEVICE_UPDATE_POLICY.md), idle check and advance notice. Save the chosen schedule and verify the server acknowledgment before claiming activation. Test with the phone closed and separately confirm typed journals/voice organization continue to save.

Pause through Settings (enabled=false), or operator `pause_hwmt_cron.sql`; retain managed ownership, jobs/results and all source data. Already-dispatched provider work cannot be retracted. Do not drop tables or re-enable an older local writer as an automatic rollback. Reverse privileges/triggers only after inspecting active jobs/new findings; preserve new data and coordinate compatible clients.

## Candidate activation and rollback

After separate approvals: install compatible clients, pause/drain the current worker, re-read production function definitions and verify the candidate fingerprints, apply the reviewed SQL transaction, then deploy the worker with `prompt.mjs` and the existing shared project-binding module. Reconfirm service-only access, unauthorized rejection, synthetic exact-source/retry behavior and a genuine scheduled closed-phone run before resuming normal scheduling. No historical sweep or personal source rewrite is authorized. Rollback pauses execution and preserves receipts/originals/results; do not reinstall an older client that can strip typed sources or reject Connection. Database source-prefix enforcement intentionally rejects such older writes.

## PR #1 readiness corrections — local candidate

Historical implementation evidence; not the current deployment status. See [Status](STATUS.md#hwmt-full-original-source-candidate).

`20261110180639_hwmt_recovery_readiness.sql` replaces claim/finish functions without rewriting rows. Interrupted sessions are deferred until `session_contributions` matches the same owner, session, day and exact revision. This reuses the organization receipt written after local recovery settles; it adds no transcript fields or new table. The existing receipt guard makes organized source text immutable. A missing receipt deliberately postpones that day, including its other sessions, while later eligible days remain available. Organization/upload failure can therefore delay HWMT until the receipt arrives; elapsed time is not treated as proof of recovery completion. Finish rechecks readiness for older leases and returns them to recoverable `waiting/recovery_pending` rather than saving premature findings. Genuine post-analysis source changes still preserve findings for review.

The invoker RPCs need `service_role` SELECT on receipts; the additive migration grants only that new read privilege. Owner/session/day FKs and authenticated-owner RLS are unchanged. An empty or assistant-only revision set becomes durable `held/no_user_speech`, without a model call or findings write. The scheduler skips that exact held job on later ticks; a new source/revision produces a new fingerprint and can be considered normally. No sources, jobs or earlier findings are deleted.

These changes require reviewed production migration **and** Edge worker deployment. Neither was performed for this review. Apply the migration first so existing leases are protected, then deploy the worker; inspect existing held jobs separately rather than automatically clearing source-review decisions. Rollback is to pause the runner and preserve jobs/results/receipts, not restore the known unsafe claim behavior. Physical closed-phone acceptance remains outstanding.

## Travel time-zone reporting

The client listens for Foundation’s system-time-zone notification and uses the existing schedule refresh in foreground/background sync to catch missed changes, relaunch and reconnect. It reads `TimeZone.autoupdatingCurrent.identifier`. A conditional owner-scoped PATCH sends only `time_zone` and `updated_at`, matching the previous zone and exact server timestamp. It never invokes the consent/schedule-enabling RPC, creates a schedule, changes the chosen minute/threshold/activation day, or re-enables paused analysis. Same-zone reads do not write. Existing owner RLS and schedule validation apply; no schema or worker change is needed.

Both account and consent generations are checked around dispatch/acknowledgment. A competing schedule edit fails the conditional update and reloads on the next sync. Lost responses converge by rereading the server. Reporting requires combined consent. A suspended/terminated/offline app cannot report immediately: the server continues using its last acknowledged zone. A notification during a busy refresh is retried by later sync. Multiple signed-in active devices share one schedule; their latest successful reports can alternate the zone. No primary-device selection or location tracking is introduced. Installation/acceptance state belongs to [Status](STATUS.md#automatic-travel-time-zone-candidate).
