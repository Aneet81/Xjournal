# Supabase backend

Owner-approved November 2, 2026. [Requirements](../REQUIREMENTS.md) owns behavior; [Status](STATUS.md) separates deployed schema, builds and actual user acceptance.

## What syncs

SwiftData remains the immediate offline store. Supabase backs up journal snapshots, **Health / Wealth / Mood / Time only**, one compact raw session per real Talk, both speakers’ complete speaker-labelled transcript, and per-session organization receipts. Unmarked old development sessions, legacy drafts and all audio stay local. Existing Sheets journal-only sync remains independent.

`SupabaseBackup` owns email sign-in, preview/approval, immutable snapshots, revision receipts, pause/retry and restore. `SupabaseSnapshots` maps all fields without normalizing old time/hour strings. `SupabaseSettingsView` is pushed from Settings; no extra tab or normal-screen transcript display. Automatic backup runs every 30 seconds while active and after a saved talk; iOS background delivery is not guaranteed. In-flight changes remain different from the acknowledged hash for the next pass. Sheets success never acknowledges Supabase, or vice versa.

## Save and upload timing

- Start and every received user/assistant caption fragment save immediately to SwiftData; microphone audio stays local. Local persistence protects against network loss/restart and is not proof of cloud receipt.
- End freezes the final script locally. A matching raw session/revision acknowledgment precedes the full organizer request. The provider result persists before one atomic journal/receipt application; the joint cloud digest acknowledgment is recorded for audio cleanup. Older partial checkpoints remain compatibility data. [Recovery contract](ORGANIZATION_RECOVERY.md).
- Raw session checkpoints run independently of extraction, including pending/read-only organization; new legacy conversation/fragment snapshot uploads are disabled. Approved, signed-in backup retries every 30 seconds while the app is active and is requested when a processed talk changes `savedDay`. Background/locked UI does not guarantee this foreground timer will run; the current nightly BG handler only drains Sheets. Do not claim guaranteed cloud delivery on End/background.
- Sheets receives committed daily journal snapshots only (including supported partial progress), immediately after processing commits and through the existing foreground/manual/nightly retry queue. It never receives raw conversation dialogue. Its pending counter is about those daily snapshots, not failed/pending talks.

## Scheduled HWMT backend — deployed, user activation pending

The deployed migration adds three owner-scoped tables: one schedule per Auth owner, durable analysis jobs belonging to a journal day, and source links with composite FKs to both job and session. Existing daily_findings retains native-format results; guard/lease/revision checks separate worker ownership from mobile uploads. No new per-caption rows or transcript duplicates are stored in these tables. The worker/cron/secret activation is separate from migration and phone installation; the Edge worker and minute cron are verified active/idle, while client build 18 is installed and owner schedule activation remains pending. [Complete table purpose, stable keys, parent/child map, readers/writers, retries, JSON references and deletion contract](HWMT_BACKEND.md).

## Manual journal input

Journal plus/time saves commit locally before requesting the existing owner-approved `sync()` path. No organizer or other model call is made by saving. Offline/paused/unapproved backup retains the local entry and uses existing retry/approval behavior; local success is not cloud acknowledgment. Optional `wakeEditedAt` and `sleepEditedAt` payload fields preserve the per-field manual edit limit on cloud restore; missing historical values decode as nil. These are properties of the existing owner/day journal, not new tables or relationships. An old app that rewrites the payload can omit these markers; this is an app-level limit, not a database-enforced cross-version lock.

## Schema-4 rollout

`20261108173839_full_transcript_session_packages.sql` is deployed under hosted version `20261108190259` after explicit approval. Hosted synthetic rollback checks passed; do not reapply the tracked filename as a missing migration solely because the tool assigned a different timestamp. It adds full-script validation/receipts and exact source-revision protection using a parent row lock. No new table or history rewrite. Pending old requests replay their old format before promotion; existing history readers remain. [Rollout and rollback](TURN_CAPTURE_STAGE.md#rollout-and-rollback). Production evidence below describes the previously deployed schema-3 baseline.

## Schema and privacy

Current session implementation: `session_conversations` stores schema-4 plain scripts with owner/session identity and revision. `session_contributions` links the exact closed source revision to its journal day and prevents duplicate application. Journals can back up while raw uploads are pending; receipts wait for raw acknowledgment. Build 15 reads only retained tables and filters authenticated retired source IDs. Old cloud conversation/fragment/daily tables and legacy receipts were removed by the approved retirement; local evidence and historical decoders remain. See [session contract](TURN_CAPTURE_STAGE.md) and [retirement evidence](LEGACY_SESSION_RETIREMENT.md).

Project: `jkftnlojybmfasszikbx` (XJournal). Historical original schema (superseded by the deployed contract below): six original tables: `journal_entries`, `daily_findings`, `conversations`, `transcript_fragments`, `journal_contributions`, `import_batches`. Common columns: owner `user_id`, stable `record_key`, optional `day_key`/`conversation_key`, structured `payload` JSONB, server revision and updated timestamp. JSON payloads preserve the original model strings/timestamps and optional values; daily findings have only four content fields plus date/source metadata. No audio filenames or credentials are uploaded. The formerly reserved `import_batches` table was empty and is now retired; current per-record import receipts are local.

Journal key is ISO local day, unique per owner; conversation key is the existing UUID; fragment key is the existing conversation/event identifier; contribution key is its conversation UUID. Composite foreign keys prevent cross-owner parent references. Auth identity references `auth.users`.

All original tables have owner SELECT/INSERT/UPDATE RLS; anon has no access and clients have no DELETE privilege. Confirmed Auth email must also match the privately provisioned owner allowlist. The narrowly privileged lookup lives in the unexposed `journal_private` schema; the public wrapper and sync RPC are security invoker. Allowlist email/account details are not committed. The existing private Storage bucket is unused.

This is **not end-to-end encryption**: project administrators retain database access. No automatic retention/deletion. Device local records are not hidden by signing out; only cloud access stops. Local journal is bound to the first approved/restored account; another account cannot attach it. Tokens use the SDK's dedicated Keychain storage. Public app configuration uses the publishable key, never a service-role/secret key or database password. Existing direct OpenAI Keychain use is unchanged.

## Setup / migrations

1. Install the official Supabase CLI; inspect `supabase --help` and each subcommand's help (CLI major versions differ).
2. Migrations under `supabase/migrations/` are ordered, additive and contain no real diary data. For a new project, link to the intended project, inspect `supabase db push --help`, then apply pending migrations using the CLI. For this project the original three migrations and daily-dialogue/identity migrations were already applied with MCP; **do not paste them again**. Local filenames have been reconciled to the actual hosted migration versions. Check `supabase migration list` before any future CLI push.
3. Provision the owner's email privately in `journal_private.owner_emails`; no public editing policy. Confirm the email through Supabase Auth. Owner enrollment is complete. New registrations are now disabled with explicit owner approval and saved/API-readback proof (`disable_signup: true`); existing owner email sign-in remains enabled.
4. Allowed Auth redirect: `journalvoice://auth` (configured in the hosted project). Open the email link on the same iPhone that requested it (PKCE). The code field also supports email OTP when the mail template includes a code. Do not paste sign-in links/codes into Git or this chat.
5. Set `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` in your environment or merge them into ignored `.env.local`, following [.env.example](../.env.example). Run `python3 scripts/configure_supabase.py [optional-dotenv-path]`. It accepts only public keys and generates ignored `Config/Supabase.local.xcconfig`. Native apps do not automatically load dotenv files. Never overwrite an existing OpenAI key file just to configure Supabase.
6. Open the root Xcode project. `supabase-swift` is pinned to 2.55.6, with transitive versions committed in `Package.resolved`. Build/install in place; do not uninstall to migrate.

## Historical voice retrieval

[Single-day memory](DAY_MEMORY.md) uses the signed-in owner client to SELECT retained session scripts, journal entries, findings and session receipts. It normalizes these into local compatibility DTOs; those DTO names do not imply reads from deleted cloud tables. Source disagreements remain visible coverage limits. Build 15 authenticated phone reading passed; new physical Talk acceptance remains separate.

## First upload and restoration

In **Settings → Supabase**, sign in with the owner email → Review records to back up → inspect counts and three sample days → Approve upload and enable backup. No journal upload happens merely from signing in. Original DOCX/JSON/store backups stay intact and ignored by Git.

Each bounded batch (50 records) is a transaction through `sync_journal_records`. Stable keys prevent duplicate days/events. Identical payload retries return the same revision. Changed payloads must supply the last acknowledged server revision; stale or unknown conflicting copies stop with an error. Parent tables precede children. Partial network progress is safe to resume; there is no claim of one global transaction for the entire archive. Successful server receipts are persisted separately from Sheets flags.

Cloud restore is explicit: review counts/sample → Restore missing records. A differing existing local record stops the entire local transaction, preserving both copies. Missing-only restore is conservative, not automatic multi-device conflict resolution. There is no general conflict editor; the separate original-date review changes verified local day pins only. Audio is unavailable after cloud-only restore; received words/receipts remain. Download pagination is 500 rows; pause remote editing during a full restore (no cross-request snapshot guarantee).

## Verify / rollback

- Run `SupabaseBackupTests`: literal strings, zero/null rating, intentional repeats, both speakers, no audio/development upload, restore/replay and conflict rollback.
- Run `supabase/tests/owner_isolation.sql` against a test project, or via MCP on this empty project: all synthetic users/records are enclosed in a rollback. It checks anonymous/nonowner denial, spoofing, idempotence, stale/missing revisions, four-pillar restriction, foreign keys and batch rollback. Never add private fixtures.
- Real acceptance: sign in, preview/approve, read back counts and exact source fields in Table Editor; submit a second talk and retry to confirm a second session row and the same organized journal day; pause network and reconnect; restore into an isolated test store. Initial owner sign-in/preview approval/upload/readback passed November 2: 998 cloud records, 10,302 fields, zero mismatches against a fresh phone store. A newly recorded talk and separate physical-device restore remain acceptance checks.
- For content readback, `scripts/supabase_backup_manifest.py <private-store> <private-output.json> --timezone America/New_York` creates typed field fingerprints and numeric timestamps without exporting diary words. Compare all records/parent/date keys through owner-scoped SQL reads; metadata timestamps allow one microsecond of numeric tolerance. Output identifiers/hashes still belong under ignored private work paths.
- To stop cloud writes, Pause Supabase backup or Sign out. Local saving and Sheets remain. Do not drop tables/reset the local store as rollback.

## Current hosted Auth notes

Owner email sign-in is confirmed. Automatic approval review initially blocked disabling new registrations until the owner explicitly approved that setting. Approval was received, the setting was saved, and both reloaded dashboard and Auth settings API verify it is disabled. Email sign-in/confirmation stay enabled; anonymous sign-in is disabled. RLS independently denies every nonowner.

After enrollment the Auth advisor reports [leaked-password protection disabled](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection). This app uses email links/codes, not password login; no password was provisioned by this work. Password-based protection/plan availability has not been changed. Do not claim the latest advisor run has zero findings.

## Active compact sessions and retained compatibility

The owner's session-per-row choice supersedes the daily raw-dialogue design. Build 15 and production now use schema-4 plain scripts. Legacy raw tables/RPCs are retired, schema-3 writes are rejected, and owner-scoped retired-ID checks prevent old phone copies returning. See [current session contract](TURN_CAPTURE_STAGE.md) and [completed retirement](LEGACY_SESSION_RETIREMENT.md).

## Historical daily conversation records

`daily_conversations` is an additional owner-RLS table: **one owner/date row**, `payload.sessions[]` in session-start order, each with `turns[]` containing speaker, exact concatenated text and original fragment IDs. Same-time ties use stable IDs/sequence. Audio timestamps order captions; absent timestamps fall back to sequence as the ordering key. Original `conversations`, `transcript_fragments` and contribution receipts remain the recovery ledger; none were deleted or rewritten. Recovered audio text is separately labelled, not invented as original turns.

`sync_journal_records` serializes an owner's bounded upload transaction, checks revisions and stable date/session metadata, saves source rows, then refreshes each touched daily record before committing. Identical retries do not change source/daily revisions. Partial uploads are explicitly marked by received/expected counts and `captureComplete`; this is not a claim that an entire multi-batch session uploaded atomically. A failed batch rolls back its source and daily updates together. Direct table edits bypass the derived refresh; app writes must use the RPC. The owner may explicitly refresh their own date through the invoker function. No privileged client key or RLS bypass was added.

The local read/restore bridge requires exact proof validation and matching original conversation metadata; it never invents applied/close/recovered state. Unknown or duplicate restore records and local-only identity collisions fail before writes. Writer and reader allowlists are separate: daily rows are read, never uploaded as competing legacy snapshots.

Original fragments and contribution payloads are immutable, and a session's identity/date/start and captured sequence cannot be replaced or reduced. New dialogue uses new stable event/session IDs. The new table is derived, so snapshot restore retains original metadata and can reconstruct fragments from verified v2 daily proofs. Legacy daily projections still require their originals. Voice retrieval selects one validated caption source per session; original fragments are not deleted. Dynamic recovery/organization metadata remains in original conversation/receipt rows during this bridge stage.

## Organized daily journal and HWMT

Journal data remains **one `journal_entries` row per date**: reflective sections accumulate, scalars keep the latest clear chronological report/correction. Local receipt checkpoints protect manual edits/clears and intentional repeated statements. The new local HWMT stage keeps one daily_findings row with optional batch/source metadata; it counts 1,200 new user words, waits for genuine End and analyzes both speakers’ labeled dialogue. Short ended sessions combine; day-end catches up the remainder. A blank journal shell provides the existing findings FK parent without inventing journal content. Existing legacy findings remain; new batch/correction history is retained. This HWMT behavior is installed in build 5; physical Talk/overnight acceptance remains. [HWMT contract](HWMT_BATCHING.md).

Verification: run both `supabase/tests/owner_isolation.sql` and `supabase/tests/daily_conversations.sql` (synthetic fixtures, rolled back). The daily test covers out-of-order captions/sessions, partial coverage, retries, immutable sources/date, one daily row, rollback and anonymous/nonowner denial. Additive migrations do not reset originals. To stop using the projection, keep its table/data and pause backup; do not drop source tables or uninstall the app.

## Retained daily-v2 checkpoint contract and concurrency limits

The local repair rejects negative times, non-maximal adjacent speaker runs, unreadable required native metadata, and non-string source identities. Six exact RPC-accepted/read-back synthetic documents round-trip through the native reader and restore. Numeric timestamp sorting uses Double precision to match the client; original proof bytes remain unchanged. Missing timestamps stay unknown and generate nonblocking inference warnings. This is tested contract coverage, not a proof over every possible JSON/OS timezone value.

Source audit confirms legacy refresh and checkpoint share the owner/day advisory key, and competing logical session/date requests use the normalized UUID lock. Isolated interleavings, stale conflicts and retained legacy-only writes pass. The later guarded native gate additionally passes real Auth JWT/REST, concurrent HTTP and separate PostgreSQL connections with observed lock waits; hosted/Swift SDK acceptance remains pending. One-connection PGlite alone does not test simultaneous sessions. The local timezone fix now pins original conversation envelope days and preserves journal dayKey/date exactly across NY/LA/UTC restore and re-upload. Unknown legacy day identities are excluded with a visible hold count while independent records upload; they are not deleted. Phone acceptance remains pending. No source row, production function or credential was changed by this review.

Conversation day pins stay local and do not alter ConversationBackup JSON/digests. Restore validates journal/finding/conversation/fragment/contribution envelope identity before replay deduplication. A malformed envelope is rejected even when its payload matches an existing local object. Capture reports distinguish held legacy days from backed-up available records; first-upload preview and ongoing Settings status expose the hold. No production schema/function/data change was made for this local fix.

## Reviewing unverified legacy journal days

Use the metadata-only snapshot audit in [Verification](VERIFICATION.md#saving-stage-acceptance-checks-november-5) before planning a pin backfill; do not derive missing original days from today's timezone. The retained 17 real conversations currently have trustworthy local evidence and match live UUID/day metadata; no historical correction was applied. If a future hold has an identical cloud payload and validated original envelope, the explicit cloud restore review can pin it locally without redating source timestamps. Full restore still requires its entire set to be conflict-free. The separate Settings original-conversation-date review fetches only held conversation/receipt evidence and can apply matching local pins despite unrelated journal conflicts. Source payload or strong-evidence conflicts still reject that narrow action; there is no freeform date override/general conflict editor. Held sources remain local with Settings warnings while independent records can back up.

The reproducible native test harness, exact scope, direct-REST startup workaround and stopped-service evidence are in [Verification](VERIFICATION.md#real-local-auth-rest-and-concurrent-postgresql-gate). It never targets the hosted project. The local gate confirms that later legacy-only evidence requires explicit catch-up before cutover; successful independent uploads do not prove that this reconciliation happened.

## Historical legacy-source reconciliation — now retired

Historical only: this RPC was removed by the approved November 8 retirement. `20261106120805_reconcile_daily_conversation_sources.sql` was deployed after November 6 approval. The earlier local draft filename was 20261105232222; its SQL body is unchanged. Hosted rollback-only synthetic checks pass; no real historical session was reconciled by deployment. The explicit owner-invoker RPC accepts a reviewed canonical session plus expected session and original-conversation revisions. It freezes legacy writes while checking complete exact stored-source coverage, keeps prior raw proof bytes and all non-derived metadata, and changes only the target daily session's derived turns/proofs/revision. Exact retries are idempotent; stale snapshots conflict. Normal closed-checkpoint writes remain forbidden; old outbox retries return 40001 and preserve the phone copy.

Actual local JWT/SDK readback and native restore verify the repaired fixture, with original fragments retained and also when restoring from daily proofs plus metadata alone. The engineering harness remains the caller for server-side repair. The staged app now discovers a repaired closed checkpoint and offers explicit local reviewed-copy acceptance, preserving original retries and acknowledgments; it does not auto-rewrite a stale outbox or journal source. A verified writer cutoff/catch-up and hosted/physical acceptance remain activation gates. [Detailed proof](VERIFICATION.md#sdk-source-reconciliation-and-narrow-day-recovery-november-5).

[Server checkpoint recovery](SERVER_CHECKPOINT_RECOVERY.md) uses existing authenticated SELECTs for all closed phone records, including fully acknowledged ones. Day revision heads avoid repeat transcript downloads; manual review/acceptance and a new process re-read bodies. Acceptance is local-only and source-preserving; source conflicts remain visible. No schema or RPC migration was added for this workflow.

## Staged topic candidate reads

Topic search uses ordinary SELECT under the existing owner RLS: explicit user_id filter, past local day bound, literal case-insensitive JSON text-field predicates, newest-first order and three metadata rows maximum. TopicMemoryCandidates contains the SDK query; SupabaseBackup checks SDK session user plus generation before/after it. Only two matching journal rows are then read using the existing reader’s journal-only mode; full exact-date reads remain unchanged. No RPC, migration, new grant, index, profile write or hosted configuration change is required by this baseline. `supabase/tests/topic_memory.sql` verifies the SQL predicate/limits and owner/nonowner/anon RLS in isolation; the Swift test intercepts the real SDK request shape. These do not establish actual hosted PostgREST parsing, Auth delivery, scan performance or phone behavior. [Runtime/coverage](DAY_MEMORY.md#bounded-topic-recall-during-talk).

The subsequent relevance gate also runs the actual Swift SDK through retained synthetic local Auth and direct PostgREST: raw logical JSON filter parsing, owner readback, all-keyword source evidence, repeated-query cache, SDK-session reload and full-day reading pass. The anonymous request returns PGRST301 (rejected JWT), so it is authentication-denial evidence; existing isolated SQL tests establish table RLS separately. Both integration runs add only two synthetic unused-date journal rows each; four rows remain retained, with no deletion or migration. Owned gateway/REST/Auth/database services are stopped afterward and ports 54321/54322/54350/54351 are closed. This is not hosted or physical-phone acceptance.

## Local privacy and restore-scope repair

Restore previews now carry an owner/generation scope; applying them checks the SDK’s current account. Owner acceptance, upload approval and backup receipt handling also revalidate account identity and clear stale cached views on mismatch. Synthetic SDK/REST and held-response tests are described in [Verification](VERIFICATION.md#privacy-and-backup-local-hardening-november-6); this does not establish new hosted RLS/dispatch-race acceptance. No backend migration or credential changed. [Coverage table and retention gaps](PRIVACY_BACKUP.md) distinguishes acknowledged journal/transcript/final-receipt rows from local-only audio, partial organization, recovery attempts, profile, usage and pending staged data. Thirty-day local transcript pruning remains inactive.

HWMT backup extends the existing JSON payload with optional completed batch/source/coverage metadata. The owner-approved additive guard 20261106192315 is verified installed with hosted rollback tests: one invoker function/trigger on daily_findings rejects an old fresh-revision writer stripping or changing prior batches, preserves legacy evidence and validates the embedded owner. It adds no table/RPC and changes no Auth/RLS/grants on existing tables. Local pending prompt snapshots are excluded. RLS/CAS and parent constraints remain; source semantics are validated by the phone, not independently re-proved by the database. Conflicting HWMT rows upload separately from ordinary journal/receipt groups; competing-device conflicts stay visible for review. Inspection after approval found the reviewed migration already recorded, so it was not reapplied; original applying actor is unverified. Function body, invoker/search-path configuration, revoked direct client execution and enabled trigger match source. Nine-table fingerprints (5,165 rows) remain unchanged and synthetic users/allowlist entries are absent after rollback. [Hosted evidence and remaining device gate](VERIFICATION.md#contextual-hwmt-1200-word-stage).

## Backup snapshot performance

Active ordinary backup now uses `CaptureSelection.activeBackup`; receipt bootstrap uses `.contributionReceipts`. Full capture remains the restore/conflict default. Relevant conversation identity/pin and receipt validation still run, while excluded legacy conversation/fragment payloads are never built by those active paths. This fixes verified recurring main-thread archive work, with synthetic equivalence/performance tests and no backend change or data deletion. [Evidence and physical acceptance gate](HANG_INVESTIGATION.md).

## Durable profile decisions

The additive `profile_decisions` row stores the approved decision subset for one owner, under the same Auth/allowlist and revision-checked sync RPC. It has no journal/day FK because decisions can outlive unavailable evidence; source validation still controls sharing. [Payload, grants, restore and rollout](PROFILE_BACKUP.md). No diagnostics, raw audio or derived timing/scan caches are sent.

## Manual day rating

New journal snapshots always contain `payload.rating` (number or JSON null). Existing JSONB and revision-checked `sync_journal_records` accept this without schema migration. Manual taps update the local entry and request this same authenticated writer; there is no OpenAI request or independent direct-table update. Confirmation requires the current snapshot digest to match its saved receipt. Missing/null rating is equivalent only for comparison, preserving historical receipts and missing-key restore without backfill. Existing numeric ratings, including legacy decimal companion values, remain supported.

## Relationship and retirement discipline

Follow AGENTS.md's database relationship checklist for every schema change. The active session receipt joins session source to journal day; it is not an empty duplicate of either. Tables may be independent entities without children. Historical retirement is tracked in [the retirement plan](LEGACY_SESSION_RETIREMENT.md); the approved removal is deployed and build 15 is installed.

## Administrator journal display

`public.journal_entries_readable` is a deployed security-invoker view extracting dated journal fields and rating from the existing payload. It stores no duplicate records and excludes technical IDs, revisions and update timestamps. All grants to PUBLIC, anon and authenticated are revoked; use the administrator Dashboard to view it. App writes, original table and RLS are unchanged. This is a browsing view, not a journal editor or multiuser registration rollout. Migration: `20261109011446_journal_entries_readable_admin_view.sql`.


## Deployed retirement contract

The owner has selected deletion of historical raw test conversations, preserving all organized journals/findings. The [retirement plan](LEGACY_SESSION_RETIREMENT.md) owns scope and rollout. The installed client's only raw cloud source is schema-4 `session_conversations`; only current `session_contributions` link exact closed source revisions to `journal_entries`. Their owner-scoped foreign keys and unique owner/session constraint remain. `daily_findings` belongs to its owner/day journal; `profile_decisions` belongs directly to its Auth owner. Independent entities need no artificial child.

The private `journal_internal.retired_voice_sessions` table has one `(user_id, session_id)` stable key and an Auth-owner FK. It contains deletion identities and retirement time only, no words. Only the operator retirement migration writes it; authenticated owners have SELECT under RLS through the gated `retired_voice_session_ids()` RPC. Current checkpoint/direct-write guards reject these IDs. The app retains local evidence but does not re-upload retired sources or their receipts. Repeated reads are idempotent; the table is retained for as long as stale offline copies can return. Account deletion must remove these dependent identities explicitly (no automatic cascade added). It is not a public REST table.

Removed cloud readers/writers are distinct from required local compatibility models. Full snapshot capture and historical decoders still support private backups and pre-existing phone stores. Missing old raw sources after this deliberate deletion are not a reason to erase journal or HWMT records; their surviving JSON evidence references may no longer resolve to a retained raw session. Current receipts remain fully linked. Production retirement and build-15 installation are verified in [Status](STATUS.md); new physical Talk acceptance remains separate.

## Bounded month journal reads

`SupabaseBackup.readJournalMonth` is read-only over the existing `journal_entries` owner/day records. It uses the signed-in SDK client, explicit owner filter, inclusive month start/exclusive next-month start, day ordering and limit 32. At most 31 distinct in-range days are accepted; owner/generation are checked before/after the request. No new schema, parent/child relationship, receipt, migration or write path is introduced. Month transport discloses omitted oversized entries instead of claiming complete coverage; exact-day readers remain unchanged. Synthetic actual-SDK request tests cover owner/range filters, wrong-month rejection and sign-out. Hosted RLS is existing; no production write or new hosted SDK acceptance is claimed.

## HWMT recovery readiness candidate

PR #1's additive `20261110180639_hwmt_recovery_readiness.sql` changes no table or data ownership. The job/source junction still links owner/day journal parents to canonical sessions; `session_contributions` is now also read by the service-only claim/finish RPCs as exact owner/session/day/revision finalization evidence for interrupted sessions. Only service-role SELECT is added, with no receipt write privilege or new public/client access. Claim defers unreceipted interrupted days; finish returns pre-existing premature leases to waiting. Source revision and duplicate-prevention guarantees remain unchanged. Worker `held/no_user_speech` is terminal only for that source-set fingerprint, preserving every source and allowing later days/new revisions to proceed. No deletion behavior changes. This migration and worker are locally verified candidates, not deployed. [Behavior, dependencies and pause/rollback](HWMT_BACKEND.md#pr-1-readiness-corrections--local-candidate).

## Typed journal organization queue

`DailyEntry.typedOrganizationData` is an embedded local child of one journal day, keyed by a stable UUID per addition and a recorded owner scope. `manualEditVersionsData` is a local per-field generation map. JournalView writes jobs only with the original local save; TypedJournalOrganization reads/retries/removes them atomically with journal application. Explicit existing-entry enrollment leaves a local owner marker. These local fields are excluded from JournalBackup; no cloud table, FK, RPC or migration changes. The cloud parent remains the authenticated owner's journal row, using its current stable record key and revision/acknowledgment rules. Local journal deletion removes its embedded jobs. Device loss/restore does not restore unfinished jobs; already synchronized original and organized journal fields remain available. Changed-source and corrupt jobs are retained rather than silently deleted. See [organization recovery](ORGANIZATION_RECOVERY.md#typed-additions).
