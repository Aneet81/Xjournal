# Journal Voice reliability repair — updated October 3, 2026

## Device startup failure and migration fix

The September 28 signed build installed but immediately exited on the actual phone. Its crash report and launch console identified a SwiftData migration failure: mandatory destination attribute `DailyEntry.needsCloudSync` had no default for the pre-cloud database. The original on-device schema lacked this attribute, so clean simulator tests could not detect it.

The property now has a schema default of `true`, preserving old records and queuing their first cloud backup; newly created blank entries still explicitly start with `false`. `LegacyMigrationTests` creates the original schema on disk and upgrades it, asserting existing journal text, times, and rating survive. Startup now shows a retryable storage error instead of terminating if opening the store fails. No store reset or journal deletion is performed.

October 2: all 35 tests passed and the signed device build compiled. October 3: the corrected build installed on the iPhone, launched, and remained running. Its content-free health report confirms 134 total entries, all 128 historical dates at archive version 2, and no local-save failure. Both cloud configuration and the OpenAI key are present. Five entries remain pending cloud sync; the precise on-screen error is requested before changing the sync implementation.

## Feature ownership

- `JournalPersistence`: visible save failure, retry, and boolean success used to gate Done/cloud upload. No swallowed journal-save errors.
- `CloudSyncCoordinator`: one shared queue for Done, app activation, and nightly work. Uploads immutable payloads; compares the current entry with the submitted payload before clearing pending status. A Done during an upload schedules another pass.
- `CloudSyncService`: HTTPS upload, strict matching-date acknowledgement, server rejection preservation. Missing receipt date is a failure.
- `CloudSettingsView` / `KeychainStore`: owner can configure the Apps Script URL and token; replacements update existing Keychain values rather than deleting them first.
- `NightlyBackup` / `AppRootView`: foreground 23:59 timer, OS-scheduled background refresh, and activation retries. Exact background execution time cannot be guaranteed by iOS.
- `LiveSpeechRecognizer`: audio engine remains running across recognition segments; a locked relay copies audio buffers received between tasks. Overflow and repeated service failures are visible. Shorter partial results preserve already captured words. Manual edits stop dictation to prevent later callbacks overwriting corrections.
- `JournalArchiveImporter`: validates all dates/duplicates before mutation; per-record import version preserves intentional clearing. Version 2 restores hyperlink text only when the existing journal matches the old import's SHA-256, preserving manual corrections.
- `AIView`: save journal before analysis; failed finding save stays recoverable through Retry saving without another paid API request. Stored key is labelled Stored, not validated/Ready.

## Verified

- Full Xcode suite: 35 passing tests, no failures/skips/runtime warnings. Includes the legacy database migration and an actual simulator UI flow: rate today, Done, relaunch, inspect persistent rating, open historical text, check read-only presentation, and open cloud settings.
- Dedicated `MirrorJournal-LiveAI` UI scheme: actual OpenAI request with synthetic text; finding displayed and saved, relaunch retained finding, duplicate daily analysis disabled. No personal archive content was sent by this test.
- DOCX-to-private-archive comparison: 128 dates, 1,152 content cells, zero mismatches. Corrected missing hyperlink text in December 25 and December 31 entries.
- Explicitly approved Google Sheet upload: 128 dated rows in Journal!A3:L130; read back and compared 1,280 date/content values, zero mismatches. Existing 2026 row was preserved. Native table covers A1:L130.
- The corrected build installed and stayed running on the physical iPhone October 3. The bounded diagnostic confirms the historical archive loaded successfully, but does not prove phone-to-Sheet delivery: five entries remain pending. Private archive is excluded from Git along with API keys and local artifacts.

## Remaining real-device acceptance

- User records naturally, including pauses and restarts, and manually edits text.
- User taps Done for today's real journal, then verifies the row in Google Sheets. Synthetic queue tests do not prove the phone's stored token or live network connection.
- User opens 2025 dates and compares the displayed sections with the cloud sheet.
- iOS chooses background launch time; tests do not prove a nightly background wakeup will occur at 23:59.

## Reproduction

Run the normal `MirrorJournal` scheme for offline regression/UI checks. The optional `MirrorJournal-LiveAI` scheme requires the existing API key in simulator Keychain and incurs an API charge. Its synthetic store is separate from the ordinary journal database; test fixtures compile only for Debug simulators.

Run `python3 scripts/verify_archive.py <original.docx> <private-archive.json>` to compare exact fields and date placement without printing personal text.
