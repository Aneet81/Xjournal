# Journal embedding pipeline

**Document purpose:** Defines the approved derived-index workflow, recovery behavior, verification and safe activation. [Status](STATUS.md#journal-embedding-pipeline) owns delivery; [Supabase](SUPABASE.md#journal-embedding-pipeline) owns table relationships; [Requirements](../REQUIREMENTS.md#journal-embeddings) owns intent.

## Engineering brief

Goal: automatically embed all daily journal sections after a successful Supabase save, independently of journal persistence. The phone remains local-first; offline work reaches this pipeline only after an authorized upload. Scope is the pipeline, not semantic retrieval or changes to Talk. No native code, app identity, local store, snapshot format, transcript or existing receipt is changed.

Current source: `JournalPersistence` commits SwiftData; `SupabaseBackup.sync` uploads through `sync_journal_records` with expected revisions and stable owner/day keys. Identical payload retries do not write another row revision. `JournalBackup` includes displayed journal fields and separate original typed sources. Only the displayed sections are indexed here.

Approach: deterministic section-labelled canonical text (v1), SHA-256 source fingerprint, one durable job per owner/day, exact linked passages with `vector(1536)`, `text-embedding-3-small` and explicit `encoding_format: float`. The dedicated Edge secret is **`OPENAI_EMBEDDING`**, verified by secret-name metadata on November 27; the user's lower-case spelling was descriptive. The key is never fetched into the app, repository or logs. No general `OPENAI_API_KEY` or shared project header is substituted.

Files/systems: one additive migration, dedicated `journal-embedding` Edge worker, operator-only activation/pause scripts, synthetic Node/PostgreSQL tests and owning docs. No new client API or vector-search index is necessary until retrieval is implemented.

## Save and recovery contract

A lightweight BEFORE trigger sets server-owned `journal_entries.embedding_requested_at`; historical rows remain NULL. An AFTER trigger enqueues only its saved owner/day row. The queue write lives in an exception block so a queue failure does not undo journal persistence; the marker remains with the source for bounded reconciliation. This also covers transactions started before installation: no client timestamp or transaction-clock cutoff can lose a failed event. Identical complete RPC retries continue to return the existing receipt without a new save event.

Cron drains save events each minute; no webhook/provider request runs inside journal persistence. The jobs table is a durable queue using the existing backend's lease pattern. Compared with pgmq, it avoids a second message state and naturally coalesces rapid edits per journal. Reconciliation examines marked journals missing their current source fingerprint, at most 100 per invocation. Neither reconciliation nor installation enrolls unchanged historical rows. A previously existing journal that is saved/edited after installation is prospective work.

Canonical fields, in order: wake-up, study hours, work hours, right, learned, tomorrow, Journal, wrong, bedtime, rating (numeric rating takes precedence). Empty fields are skipped; names accompany each field. Internal timestamps/edit versions, typed-source arrays, conversations and AI findings are excluded. A metadata-only update preserves completed vectors. Changing indexed text invalidates the old lease and removes old derived chunks. Source revision records the claimed journal version; source hash is the authority across later metadata-only versions. A blank journal is recorded as empty without a provider call.

Passages preserve every character of the canonical source, using at most 1,000 Unicode characters / 4,000 UTF-8 bytes each. Prefer a newline or word boundary in the latter half; hard split long unbroken text. OpenAI's byte-level tokenizer cannot exceed the byte count, so each input stays below the model's 8,192-token input limit without truncation or a tokenizer dependency. Eight passages per provider batch; at most four batches per tick, with a 45-second admission budget. Typical light workloads start within the next minute, but this is not a guaranteed completion deadline. Large backlogs require further ticks.

Claim takes a fresh 90-second lease and freezes the current consent grant. The service rechecks before provider dispatch; checkpoint locks the parent, permission and job, checks the exact lease/hash/current grant/privacy state, validates the exact expected part set and dimensions, and commits a whole batch atomically. Successful partial progress survives retries and restarts. Jobs become complete only after every passage is stored; incomplete chunks remain private. Duplicate/reordered provider indexes and malformed/nonfinite vectors are rejected. Concurrent ticks cannot claim the same unexpired job. Source edits, deletion, pause or revoke/reallow reject late publication. There is an unavoidable interval between a permission check and an HTTP send; already-dispatched provider work cannot be recalled.

Provider/database failures retain work. Delays double from 30 seconds up to one hour; after eight failed/expired attempts on the same pending batch, the job is held as failed. `retry_journal_embedding(owner,day)` is service-only and resumes retained progress. Successful batches reset attempts. Error codes contain no content or provider response bodies. Crashes/lost acknowledgments may cause another paid provider request; unique owner/day/part storage and lease checks prevent duplicate committed chunks.

## Privacy and compatibility

All new tables use RLS in unexposed `journal_internal`, with no client table grants. Existing authenticated schema USAGE is preserved because conversation checkpoint/retirement readers need it. New internal functions and public service RPCs have explicit EXECUTE revocations/grants. The narrow save-event definer only enqueues its triggering row, with an empty search path. The worker has SELECT plus column-specific UPDATE on the new journal marker solely because PostgreSQL requires UPDATE privilege for parent row locking; it gains no journal-text write grant through this migration.

The worker uses the existing enabled/versioned account consent grant, independently of HWMT clock/first-day. No account consent is automatically granted or broadened by this migration. Existing combined disclosure covers relevant saved journal text sent to OpenAI; Stop AI's acknowledged server revocation prevents new admission/publication. Offline withdrawal has the existing remote-acknowledgment limitation. No new consent UI is added in this server-only phase.

The existing shared `xjournal_privacy_writes` advisory lock and deployed account/day tombstones fence dispatch/publication. Pending account deletion or a deleted/nonzero-generation day cannot run. Blocked jobs are filtered before candidate limits so other users progress. Composite cascading FKs remove jobs/chunks when the actual journal parent is deleted; the existing account deletion workflow deletes those parents. No new deletion of original journals, typed sources, transcripts, receipts or findings is introduced. New content is derived and private, but it remains sensitive data in Supabase; this is not end-to-end encryption.

## Historical review and cost

Read-only aggregate inspection on November 27 found **410 owner/day rows, 391 nonempty days, 410,416 characters / 411,229 UTF-8 bytes** across displayed fields before added labels, maximum 8,840 bytes in one day. No journal text was returned for this review. Counts are a snapshot, not a permanent limit or one-user default.

OpenAI lists `$0.02 / 1M` input tokens for this model. Roughly 100–150 thousand tokens would cost about **$0.002–$0.003** for a first pass; a conservative byte-count bound plus field labels stays around **$0.01**. These are estimates, not tokenized billing quotes; retries and Supabase database/Edge processing/storage are additional. Vector payload is 6,144 bytes per passage before row/index overhead; actual passage count/storage should be measured before approving catch-up. The historical review itself made no model call; separately approved rollout verification used only synthetic text, with evidence in [Status](STATUS.md#journal-embedding-pipeline). General historical enrollment remains off. The separately approved ten-day run and its preservation evidence are recorded in Status. Any further catch-up must identify eligible owners/dates, current permissions, current text, token/chunk estimate and stop/rollback plan for separate approval. No catch-up switch is included in automatic activation.

## Activation and rollback

Production actions require separate explicit approvals under [AGENTS.md](../AGENTS.md): migration, worker deployment and scheduler activation are concrete separate scopes; neither task implementation nor a merge supplies them.

1. Verify current production baseline and backups/restore checkpoint using existing operational procedures. The tracked migration history omits portions of the already-deployed privacy baseline; do not blindly push every pending migration or replay historical filenames. Inspect exact table shapes, installed extensions, existing grants and trigger/RPC definitions. Apply only the reviewed additive embedding migration, not unrelated pending files. No historical content rewrite is needed.
2. Deploy `journal-embedding/index.ts` with `core.mjs`, **`verify_jwt=false`**, using the existing private scheduler-header authentication pattern. Verify `OPENAI_EMBEDDING` and `HWMT_RUNNER_SECRET` secret names. The latter already matches Vault `hwmt_runner_secret` for the existing scheduler. Keep worker processing disabled until verification. Never send that secret to a client.
3. Separately approve and execute [activation](../supabase/operations/enable_journal_embeddings.sql), which enables processing and creates/replaces only `journal-embedding-runner`. Synthetic hosted fixtures and a bounded real OpenAI check need their own approved scope/spend; verify denied anonymous/client access, one source edit, retained failure/retry, duplicate ticks and source/deletion guards. Never send customer journals merely to test the worker.
4. Safe rollback is [pause](../supabase/operations/pause_journal_embeddings.sql): disable claim/publication and unschedule only this worker. Retain journal originals, marked work, partial/completed vectors and schema. The save trigger continues recording work for later resumption. An already-dispatched provider call may still cost money, but paused publication is rejected. No dropping tables or restoring old journal snapshots is required.

## Verification

Run the Node worker suite with `node --test supabase/functions/journal-embedding/core.test.mjs`. The native SQL harness creates a fresh temporary cluster from cached PostgreSQL binaries, applies the complete tracked migration chain plus explicitly empty shapes for the deployed privacy prerequisites, executes synthetic rolled-back workflow checks, and stops only its own process:

```sh
python3 supabase/tests/run_journal_embeddings.py --disposable --bin /absolute/path/to/cached/postgresql/bin
```

It never accepts a hosted database URL, uses no production credentials, and makes no provider call. This local harness alone does not prove hosted behavior, credential validity/model permission, cron latency or billing; separately authorized rollout evidence is recorded in [Status](STATUS.md#journal-embedding-pipeline). The independent reviewer must check saving/access compatibility, source/consent/deletion races and recovery, not treat compilation or local tests as hosted evidence.

References reviewed: [OpenAI embeddings](https://developers.openai.com/api/docs/guides/embeddings), [model and pricing](https://developers.openai.com/api/docs/models/text-embedding-3-small), [Supabase automatic embeddings](https://supabase.com/docs/guides/ai/automatic-embeddings), [webhooks](https://supabase.com/docs/guides/database/webhooks), [Queues](https://supabase.com/docs/guides/queues), [Cron](https://supabase.com/docs/guides/cron), and the [Supabase changelog](https://supabase.com/changelog.md). The generic Supabase tutorial is architectural guidance; it does not supply Xjournal's owner/consent/deletion/version fences.
