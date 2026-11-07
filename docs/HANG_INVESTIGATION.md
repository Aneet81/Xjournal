# Recurring backup hang investigation

The shared cause in the three supplied symbolicated iPhone reports is fixed in local source: regular backup no longer constructs legacy raw conversation/fragment snapshots that its active writer immediately discards. The timer, hang detection, retained data and compact session uploader are unchanged. Build 5 is now installed. A bounded real-phone foreground observation shows shorter no-change backup intervals without a new related hang-report file; longer and active-Talk testing remain required.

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
