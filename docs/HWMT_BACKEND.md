# Scheduled backend HWMT

## Current stage

Production migrations `20261109040948_scheduled_backend_hwmt` and `20261109041142_enable_hwmt_cron` are deployed. Edge worker version 1 is active with private secret authentication. One named minute cron job is active and returned HTTP 200 / idle; unauthenticated HTTP returns 401. The owner explicitly approved using the existing project OpenAI key privately in Supabase and completed CLI sign-in. Private secret provisioning passed; no values are in Git or logs. Existing five data-table fingerprints remained identical after schema deployment, and hosted rollback tests leave no synthetic users/settings/jobs. No user schedule is enabled yet. Signed build 18 is installed with protected data verified; the owner's chosen schedule acknowledgment and closed-phone acceptance remain pending.

## Runtime and user control

Settings → AI usage has a daily local-clock picker, server-enable toggle and explicit Save schedule. Saving keeps the existing configured word threshold (default 1,200). After handover, the backend checks cloud-saved ended/interrupted schema-4 sessions every minute. It analyzes after End when enough user words accumulate, or at the chosen clock time for a shorter remainder. Assistant words provide dialogue context only. The stored IANA time zone determines the clock/DST conversion; saving again in another zone explicitly changes it. The pinned journal date is unchanged. Late uploads and missed runs catch up on later ticks. Sessions still marked capturing are held.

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
6. Install a verified signed client after fresh backup, idle check and advance notice. Save the chosen schedule and verify the server acknowledgment before claiming activation. Test with the phone closed and separately confirm typed journals/voice organization continue to save.

Pause through Settings (enabled=false), or operator `pause_hwmt_cron.sql`; retain managed ownership, jobs/results and all source data. Already-dispatched provider work cannot be retracted. Do not drop tables or re-enable an older local writer as an automatic rollback. Reverse privileges/triggers only after inspecting active jobs/new findings; preserve new data and coordinate compatible clients.
