# Supabase backend

Owner-approved November 2, 2026. [Requirements](../REQUIREMENTS.md) owns behavior; [Status](STATUS.md) separates deployed schema, builds and actual user acceptance.

## What syncs

SwiftData remains the immediate offline store. Supabase backs up journal snapshots, **Health / Wealth / Mood / Time only**, real-journal conversations, both speakers' full received transcript fragments, and per-conversation extraction receipts. Unmarked old development sessions, legacy drafts and all audio stay local. Existing Sheets journal-only sync remains independent.

`SupabaseBackup` owns email sign-in, preview/approval, immutable snapshots, revision receipts, pause/retry and restore. `SupabaseSnapshots` maps all fields without normalizing old time/hour strings. `SupabaseSettingsView` is pushed from Settings; no extra tab or normal-screen transcript display. Automatic backup runs every 30 seconds while active and after a saved talk; iOS background delivery is not guaranteed. In-flight changes remain different from the acknowledged hash for the next pass. Sheets success never acknowledges Supabase, or vice versa.

## Save and upload timing

- Start and every received user/assistant caption fragment save immediately to SwiftData; microphone audio stays local. Local persistence protects against network loss/restart and is not proof of cloud receipt.
- End marks the conversation locally. Independently validated organization sections now update the daily entry with a local retry checkpoint atomically; accepted changes can back up to Supabase/Sheets while failed sections stay pending. The immutable contribution receipt is created only on complete resolution. Private proposal/checkpoint drafts remain local; a restored partially saved session without its ledger blocks automatic append and requires review. [Recovery contract](ORGANIZATION_RECOVERY.md).
- Supabase snapshots include real conversations/transcripts even when extraction is pending/read-only. Approved, signed-in backup retries every 30 seconds while the app is active and is requested when a processed talk changes `savedDay`. Background/locked UI does not guarantee this foreground timer will run; the current nightly BG handler only drains Sheets. Do not claim guaranteed cloud delivery on End/background.
- Sheets receives committed daily journal snapshots only (including supported partial progress), immediately after processing commits and through the existing foreground/manual/nightly retry queue. It never receives raw conversation dialogue. Its pending counter is about those daily snapshots, not failed/pending talks.

## Schema and privacy

Project: `jkftnlojybmfasszikbx` (XJournal). Six original tables: `journal_entries`, `daily_findings`, `conversations`, `transcript_fragments`, `journal_contributions`, `import_batches`. Common columns: owner `user_id`, stable `record_key`, optional `day_key`/`conversation_key`, structured `payload` JSONB, server revision and updated timestamp. JSON payloads preserve the original model strings/timestamps and optional values; daily findings have only four content fields plus date/source metadata. No audio filenames or credentials are uploaded. `import_batches` is reserved for reviewed import bookkeeping; current per-record receipts are local.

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

[Single-day memory](DAY_MEMORY.md) reuses the signed-in owner client to SELECT one requested day across the original sources plus daily dialogue. Local reader code validates v2 proofs and uses their captions once, alongside original conversation/receipt metadata. Legacy sessions retain linked fragment pages; disagreements are explicit failures/coverage limits. No sync/restore call, historical write, local fallback, schema or RLS change. Installation acceptance is separate.

## First upload and restoration

In **Settings → Supabase**, sign in with the owner email → Review records to back up → inspect counts and three sample days → Approve upload and enable backup. No journal upload happens merely from signing in. Original DOCX/JSON/store backups stay intact and ignored by Git.

Each bounded batch (50 records) is a transaction through `sync_journal_records`. Stable keys prevent duplicate days/events. Identical payload retries return the same revision. Changed payloads must supply the last acknowledged server revision; stale or unknown conflicting copies stop with an error. Parent tables precede children. Partial network progress is safe to resume; there is no claim of one global transaction for the entire archive. Successful server receipts are persisted separately from Sheets flags.

Cloud restore is explicit: review counts/sample → Restore missing records. A differing existing local record stops the entire local transaction, preserving both copies. Missing-only restore is conservative, not automatic multi-device conflict resolution. There is no general conflict editor; the separate original-date review changes verified local day pins only. Audio is unavailable after cloud-only restore; received words/receipts remain. Download pagination is 500 rows; pause remote editing during a full restore (no cross-request snapshot guarantee).

## Verify / rollback

- Run `SupabaseBackupTests`: literal strings, zero/null rating, intentional repeats, both speakers, no audio/development upload, restore/replay and conflict rollback.
- Run `supabase/tests/owner_isolation.sql` against a test project, or via MCP on this empty project: all synthetic users/records are enclosed in a rollback. It checks anonymous/nonowner denial, spoofing, idempotence, stale/missing revisions, four-pillar restriction, foreign keys and batch rollback. Never add private fixtures.
- Real acceptance: sign in, preview/approve, read back counts and exact source fields in Table Editor; submit a second talk and retry to confirm one day row; pause network and reconnect; restore into an isolated test store. Initial owner sign-in/preview approval/upload/readback passed November 2: 998 cloud records, 10,302 fields, zero mismatches against a fresh phone store. A newly recorded talk and separate physical-device restore remain acceptance checks.
- For content readback, `scripts/supabase_backup_manifest.py <private-store> <private-output.json> --timezone America/New_York` creates typed field fingerprints and numeric timestamps without exporting diary words. Compare all records/parent/date keys through owner-scoped SQL reads; metadata timestamps allow one microsecond of numeric tolerance. Output identifiers/hashes still belong under ignored private work paths.
- To stop cloud writes, Pause Supabase backup or Sign out. Local saving and Sheets remain. Do not drop tables/reset the local store as rollback.

## Current hosted Auth notes

Owner email sign-in is confirmed. Automatic approval review initially blocked disabling new registrations until the owner explicitly approved that setting. Approval was received, the setting was saved, and both reloaded dashboard and Auth settings API verify it is disabled. Email sign-in/confirmation stay enabled; anonymous sign-in is disabled. RLS independently denies every nonowner.

After enrollment the Auth advisor reports [leaked-password protection disabled](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection). This app uses email links/codes, not password login; no password was provisioned by this work. Password-based protection/plan availability has not been changed. Do not claim the latest advisor run has zero findings.

## Turn-based capture — client activation unfinished

The owner approved `daily_conversations` as the target permanent source. November 5 inspection confirms the original staged migration/RPC/compatibility trigger are installed, superseding the earlier absence record. The client remains behind an off-by-default flag; the production table is still derived and fragment uploads/readers remain active. A further local integrity repair is not deployed. Owner-approved activation work has verified private backups and an offline daily synthesis, and the resumed local safety stage adds validated daily readers/restoration. Hosted repair, historical reconciliation and device cutover remain pending. No source records were migrated or deleted. See [staging contract, isolated tests and next gate](TURN_CAPTURE_STAGE.md).

## Daily conversation records

`daily_conversations` is an additional owner-RLS table: **one owner/date row**, `payload.sessions[]` in session-start order, each with `turns[]` containing speaker, exact concatenated text and original fragment IDs. Same-time ties use stable IDs/sequence. Audio timestamps order captions; absent timestamps fall back to sequence as the ordering key. Original `conversations`, `transcript_fragments` and contribution receipts remain the recovery ledger; none were deleted or rewritten. Recovered audio text is separately labelled, not invented as original turns.

`sync_journal_records` serializes an owner's bounded upload transaction, checks revisions and stable date/session metadata, saves source rows, then refreshes each touched daily record before committing. Identical retries do not change source/daily revisions. Partial uploads are explicitly marked by received/expected counts and `captureComplete`; this is not a claim that an entire multi-batch session uploaded atomically. A failed batch rolls back its source and daily updates together. Direct table edits bypass the derived refresh; app writes must use the RPC. The owner may explicitly refresh their own date through the invoker function. No privileged client key or RLS bypass was added.

The local read/restore bridge requires exact proof validation and matching original conversation metadata; it never invents applied/close/recovered state. Unknown or duplicate restore records and local-only identity collisions fail before writes. Writer and reader allowlists are separate: daily rows are read, never uploaded as competing legacy snapshots.

Original fragments and contribution payloads are immutable, and a session's identity/date/start and captured sequence cannot be replaced or reduced. New dialogue uses new stable event/session IDs. The new table is derived, so snapshot restore retains original metadata and can reconstruct fragments from verified v2 daily proofs. Legacy daily projections still require their originals. Voice retrieval selects one validated caption source per session; original fragments are not deleted. Dynamic recovery/organization metadata remains in original conversation/receipt rows during this bridge stage.

Journal data remains **one `journal_entries` row per date**: reflective sections accumulate, scalars keep the latest clear chronological report/correction. Local receipt checkpoints protect manual edits/clears and intentional repeated statements. Findings remain one four-pillar result per completed date, based on the combined committed journal; pending sessions block analysis. A later edit makes an existing finding stale and requires the existing explicit refresh, not an automatic paid run after each session.

Verification: run both `supabase/tests/owner_isolation.sql` and `supabase/tests/daily_conversations.sql` (synthetic fixtures, rolled back). The daily test covers out-of-order captions/sessions, partial coverage, retries, immutable sources/date, one daily row, rollback and anonymous/nonowner denial. Additive migrations do not reset originals. To stop using the projection, keep its table/data and pause backup; do not drop source tables or uninstall the app.

## Reviewed checkpoint contract and concurrency limits

The local repair rejects negative times, non-maximal adjacent speaker runs, unreadable required native metadata, and non-string source identities. Six exact RPC-accepted/read-back synthetic documents round-trip through the native reader and restore. Numeric timestamp sorting uses Double precision to match the client; original proof bytes remain unchanged. Missing timestamps stay unknown and generate nonblocking inference warnings. This is tested contract coverage, not a proof over every possible JSON/OS timezone value.

Source audit confirms legacy refresh and checkpoint share the owner/day advisory key, and competing logical session/date requests use the normalized UUID lock. Isolated interleavings, stale conflicts and retained legacy-only writes pass. The later guarded native gate additionally passes real Auth JWT/REST, concurrent HTTP and separate PostgreSQL connections with observed lock waits; hosted/Swift SDK acceptance remains pending. One-connection PGlite alone does not test simultaneous sessions. The local timezone fix now pins original conversation envelope days and preserves journal dayKey/date exactly across NY/LA/UTC restore and re-upload. Unknown legacy day identities are excluded with a visible hold count while independent records upload; they are not deleted. Phone acceptance remains pending. No source row, production function or credential was changed by this review.

Conversation day pins stay local and do not alter ConversationBackup JSON/digests. Restore validates journal/finding/conversation/fragment/contribution envelope identity before replay deduplication. A malformed envelope is rejected even when its payload matches an existing local object. Capture reports distinguish held legacy days from backed-up available records; first-upload preview and ongoing Settings status expose the hold. No production schema/function/data change was made for this local fix.

## Reviewing unverified legacy journal days

Use the metadata-only snapshot audit in [Verification](VERIFICATION.md#saving-stage-acceptance-checks-november-5) before planning a pin backfill; do not derive missing original days from today's timezone. The retained 17 real conversations currently have trustworthy local evidence and match live UUID/day metadata; no historical correction was applied. If a future hold has an identical cloud payload and validated original envelope, the explicit cloud restore review can pin it locally without redating source timestamps. Full restore still requires its entire set to be conflict-free. The separate Settings original-conversation-date review fetches only held conversation/receipt evidence and can apply matching local pins despite unrelated journal conflicts. Source payload or strong-evidence conflicts still reject that narrow action; there is no freeform date override/general conflict editor. Held sources remain local with Settings warnings while independent records can back up.

The reproducible native test harness, exact scope, direct-REST startup workaround and stopped-service evidence are in [Verification](VERIFICATION.md#real-local-auth-rest-and-concurrent-postgresql-gate). It never targets the hosted project. The local gate confirms that later legacy-only evidence requires explicit catch-up before cutover; successful independent uploads do not prove that this reconciliation happened.

## Reviewed legacy-source reconciliation — local only

`20261105232222_reconcile_daily_conversation_sources.sql` is an additive local draft, not deployed. The explicit owner-invoker RPC accepts a reviewed canonical session plus expected session and original-conversation revisions. It freezes legacy writes while checking complete exact stored-source coverage, keeps prior raw proof bytes and all non-derived metadata, and changes only the target daily session's derived turns/proofs/revision. Exact retries are idempotent; stale snapshots conflict. Normal closed-checkpoint writes remain forbidden; old outbox retries return 40001 and preserve the phone copy.

Actual local JWT/SDK readback and native restore verify the repaired fixture, with original fragments retained and also when restoring from daily proofs plus metadata alone. The engineering harness remains the caller for server-side repair. The staged app now discovers a repaired closed checkpoint and offers explicit local reviewed-copy acceptance, preserving original retries and acknowledgments; it does not auto-rewrite a stale outbox or journal source. A verified writer cutoff/catch-up and hosted/physical acceptance remain activation gates. [Detailed proof](VERIFICATION.md#sdk-source-reconciliation-and-narrow-day-recovery-november-5).

[Server checkpoint recovery](SERVER_CHECKPOINT_RECOVERY.md) uses existing authenticated SELECTs for all closed phone records, including fully acknowledged ones. Day revision heads avoid repeat transcript downloads; manual review/acceptance and a new process re-read bodies. Acceptance is local-only and source-preserving; source conflicts remain visible. No schema or RPC migration was added for this workflow.

## Staged topic candidate reads

Topic search uses ordinary SELECT under the existing owner RLS: explicit user_id filter, past local day bound, literal case-insensitive JSON text-field predicates, newest-first order and three metadata rows maximum. TopicMemoryCandidates contains the SDK query; SupabaseBackup checks SDK session user plus generation before/after it. Only two matching journal rows are then read using the existing reader’s journal-only mode; full exact-date reads remain unchanged. No RPC, migration, new grant, index, profile write or hosted configuration change is required by this baseline. `supabase/tests/topic_memory.sql` verifies the SQL predicate/limits and owner/nonowner/anon RLS in isolation; the Swift test intercepts the real SDK request shape. These do not establish actual hosted PostgREST parsing, Auth delivery, scan performance or phone behavior. [Runtime/coverage](DAY_MEMORY.md#bounded-topic-recall-during-talk).
