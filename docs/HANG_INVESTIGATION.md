# Recurring app hang investigations

The original backup hang in builds 1/3/4 was fixed by avoiding discarded legacy raw snapshots in active backup. That repair remains present in build 29. It was not a guarantee against unrelated later main-thread work. The current build-29 finding and local follow-up are below; earlier installation evidence remains historical.

## Build 29 voice-history preparation hang

During PR #17 phone acceptance, typed organization and source retention passed in the UI. Owner-scoped read-only cloud checks confirmed the learning and plan substrings in both their original Journal field and organized Learned/For tomorrow fields at revision 5 on November 13. Only booleans and metadata were returned; no whole journal was exported or changed by the investigation.

The screenshot shows 668 ms. A subsequently read symbolicated physical report samples 07:25:03.392–07:25:04.086 America/New_York, build 29, duration 694 ms and main-thread CPU 655 ms. It is a representative current-build report, **not an exact match to the screenshot incident**. Its main-thread stacks include SwiftData save notification → AppRootView global observer → PersonalProfileStore.prepareTalkHistory → archiveContext/NLTokenizer. Recovery and backup saves trigger the global callback; the foreground profile refresh also repeats preparation. The old activeBackup selection remains intact. Related system file counts are not unique incident counts.

Using SwiftData's [committed-save notification identifiers](https://developer.apple.com/documentation/swiftdata/modelcontext/didsave), the local fix makes same-container save notifications invalidate RAM context only, with no fetch/tokenization on the notification path. Relevant journal/conversation/user-caption inserts, updates and deletes invalidate without relying on updatedAt. Unknown payloads invalidate conservatively; empty/unrelated saves do not. Prepared sentence records survive per-Talk sample consumption, while owner/day/calendar/decision changes prevent stale sharing. Per-Talk random selection remains. Archive results get a pre-fetch revision cache, including empty/over-bound results. Tokenizers are reused within a preparation pass, and prepared sentences avoid a second tokenization. Exact-date reading remains fresh and uncached.

Synthetic 400-day benchmark against the prior source (counters added only) reproduced the defect: 21 corpus builds and 42 archive fetch passes versus one of each on the optimized path over a cold plus 20 warm cycles. Prior cold/warm-20 times were 109.7/913.6 ms; final fixed observation was 25.1/12.8 ms on this Mac/Simulator. Regression assertions fail against the prior implementation and pass after restoration of the fixed source. These are single local measurements, not phone latency or a universal speed guarantee. Cold first-preparation still fetches committed models; physical remeasurement remains required.

The partially obscured red UI message also matches the source's mandatory bundled-2025-archive error. Startup now tolerates an absent optional development archive; a present corrupt archive still fails visibly. Automatic bundled import is disabled in Release, and no private archive was restored to the bundle. PR #6 independently changes this importer and release packaging; reconcile those guards at integration, and do not treat this fix as PR #6 artifact verification.

Technical evidence is private under `/tmp/journal-pr17-technical-20261113/`: fixed-schema Diagnostics only, filtered system-report metadata and one exact app hang report. No journal, transcript, audio or recovery-content files were copied. Diagnosis made no direct database/schema/settings changes; the later authorized one-time app organization is recorded separately. Final regression/phone results are recorded in [Verification](VERIFICATION.md#typed-journal-organization-and-yesterday-rating--november-13-verification); build 30 is installed. The owner confirmed no red banner or hang warning during the requested roughly 90-second foreground/scroll check, and a subsequent new-installation-path report count remains zero. This bounded case passes; reporting delay, exact cold latency and longer/other workloads remain unverified.

## Evidence and image limitation

Read-only evidence is under `/Users/aneetkc/.cache/dot-hang-investigation/reports/`: `hang-780.ips` (build 1), `hang-661.ips` (build 3), `hang-618.ips` (build 4). All three are symbolicated physical iPhone 13 Pro Max/iOS 26.6.2 reports. Their heaviest main-thread stacks pass through `SupabaseBackup.sync` → `captureAvailable` → `SupabaseSnapshots.captureWithDayHolds`, including SwiftData `VoiceTranscriptFragment.sequence` sorting and JSON conversion. The build-4 report samples November 6, 23:11:09.569–23:11:10.188 New York time and records 601 ms main-thread CPU. Fixed-schema technical logs show `journalBackupStarted` at 04:11:09.555Z and `journalBackupCompleted` at 04:11:10.048Z with count=0. Similar no-change backup events repeat on the foreground loop. Builds 1/3 have the same stack before the technical logger existed; the new logger is not the evidence-backed cause.

The index's 341 related files include tailspins/reports, not 341 proven unique incidents. Screenshot clocks show the lock-screen/notification display time, not necessarily the sampled hang time. Three exact Library originals (IMG_6354.PNG, IMG_6356.PNG, IMG_6357.PNG) were resolved and read in image-file mode; only image pointers and extracted descriptions/OCR were returned. Current supported materialization failed for all three. No local image bytes or visual pixel inspection were established; the originals were not attached as readable photos in this engineering session. This limitation does not replace the independently inspected iPhone stacks with screenshot summaries. Exact image identities and download outcomes remain privately recorded outside Git.

## Cause and narrow fix

The old active writer called full capture, fetching/sorting/JSON-encoding historical fragments and encoding conversation payloads, then discarded those rows because compact per-session storage had replaced their uploads. Receipt bootstrap repeated full capture merely to obtain contributions. This happened on MainActor even when all digests already matched server receipts and nothing was sent. A task wrapper on the same actor would not remove the work; see [Apple's hang guidance](https://developer.apple.com/documentation/xcode/improving-app-responsiveness).

`SupabaseSnapshots.CaptureSelection` now has three explicit paths:

- `full` remains the default for existing capture, lossless restore and conflict checks, including local-only/development/held source records.
- `activeBackup` constructs journal, finding and eligible contribution records. It never fetches/sorts fragments or constructs conversation payloads.
- `contributionReceipts` additionally skips journal/finding construction during receipt bootstrap.

All paths retain the existing relevant-conversation day validation, pin establishment/persistence, held IDs and receipt eligibility rules. Active backup still applies owner checks, legacy versus session receipt routing, acknowledged closed-parent gating and deferred-receipt counts. Compact source capture/outbox/retries, storage schema, cloud API/RLS, raw data and the 30-second best-effort cadence are unchanged. No live SwiftData objects are moved across actors. Reverting the code is a source rollback, not a storage migration/deletion.

## Synthetic performance and correctness proof

Debug Simulator, five samples per path. The persistent synthetic archive has 391 journal days, 21 real-journal sessions, 5,000 fragments, 18 receipts and four findings. Each capture sample uses a fresh ModelContext; the OS/filesystem cache is not cold. Rows/digests are compared by stable identity, not unspecified SwiftData fetch order. The old-work baseline is full capture followed by the original raw-row exclusion and retained-record digest work. The active result contains the same 413 journal/finding/receipt records. All 5,000 raw fragments remain after every sample.

| Measured work | Median ms | Maximum ms |
| --- | ---: | ---: |
| Previous full capture → filter → digest | 517.28 | 536.66 |
| Active capture → digest | 67.12 | 72.35 |
| Receipt-only capture → digest | 4.65 | 6.03 |
| Actual no-change `SupabaseBackup.sync`, mocked cached Auth/SDK transport | 68.28 | 79.91 |

That is about 87% less median snapshot/digest time (7.7× faster) in this fixture. The last row uses a warm in-memory synthetic store with the same archive dimensions, seeded exact acknowledgements, and the real coordinator/SDK path under URLProtocol; it dispatches no sync RPC. It is not real hosted network/auth latency. Journals/findings, day validation, receipts and their digests still execute on MainActor; the work is reduced, not eliminated. Larger text/HWMT metadata or a slower/loaded phone can still take longer. No universal responsiveness bound or elimination of all possible hangs is claimed.

Focused 32-case verification and final **466 XCTest + 11 Swift Testing cases** pass, zero failures/skips/runtime warnings; paid Live/native-network suites excluded. Three Python diagnostic-reader tests pass. Coverage includes narrow/full payload and digest equivalence, full lossless restore/conflict checks, unknown/conflicting days, durable weak pin resolution, held receipts, development-source preservation, excluded invalid raw fields, authenticated owner isolation, deferred receipts and compact outbox behavior. The initial test pass exposed two fixture assumptions: receipt fetch order is unspecified and SQLite normalizes NaN; identity comparisons and an infinity fixture test the intended contract without changing production behavior.

## Artifacts and next gate

- `/tmp/journal-hang-focused2.xcresult`, `/tmp/journal-hang-regression.xcresult` and companion logs. The benchmark JSON is printed as `HANG_BENCHMARK` / `HANG_SYNC_BENCHMARK`; the snapshot benchmark is also an XCTest attachment.
- Private reproducible summaries: `hang-investigation-20261107/benchmark-focused.json`, `benchmark-final.json` and `screenshot-access.json` in the separate task workspace. No private journal or audio was used as a benchmark fixture; raw reports/screenshots are not committed.
- Signed candidate/build evidence is recorded in [Verification](VERIFICATION.md#recurring-backup-hang-fix) and [Status](STATUS.md#recurring-backup-hang-fix). The implementation stage left build 4 unchanged; build 5 was subsequently installed after authorization and backup verification.

Build 5 installation on November 7 passed exact provenance/signature, fresh independent-backup, idle/unlocked and advance-notice gates, followed by successful in-place installation, normal launch and content-preservation checks. Four foreground no-change cycles measured 125–131 ms (median 127 ms) in the fixed-schema log, with no new related hang-report file during roughly 2½ minutes. These are elapsed event intervals, not main-thread CPU measurements or proof of universal responsiveness. No Talk/recording, uninstall/reset or paid AI test was initiated. Active-Talk/offline/lock and longer observation remain. See [verification](VERIFICATION.md#recurring-backup-hang-fix).
