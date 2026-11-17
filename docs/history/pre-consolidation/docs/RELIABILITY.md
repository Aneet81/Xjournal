**Document purpose:** Historical reference: preserves pre-consolidation migration, voice, and Sheets reliability incidents. The original body below is retained as evidence, not current instructions; begin new work with the repository-root AGENTS.md.

# Journal Voice reliability repair — updated October 3, 2026

## Device startup failure and migration fix

The September 28 signed build installed but immediately exited on the actual phone. Its crash report and launch console identified a SwiftData migration failure: mandatory destination attribute `DailyEntry.needsCloudSync` had no default for the pre-cloud database. The original on-device schema lacked this attribute, so clean simulator tests could not detect it.

The property now has a schema default of `true`, preserving old records and queuing their first cloud backup; newly created blank entries still explicitly start with `false`. `LegacyMigrationTests` creates the original schema on disk and upgrades it, asserting existing journal text, times, and rating survive. Startup now shows a retryable storage error instead of terminating if opening the store fails. No store reset or journal deletion is performed.

October 2: all 35 tests passed and the signed device build compiled. October 3: the corrected build installed on the iPhone, launched, and remained running. Its content-free health report confirms 134 total entries, all 128 historical dates at archive version 2, and no local-save failure. Both cloud configuration and the OpenAI key are present. Five entries remain pending cloud sync; the precise on-screen error is requested before changing the sync implementation.

## Feature ownership

### October 4: one row per date repair and workflow audit

- Prior verification proved upload/acknowledgement but did not test a later Done with a different revision ID. Live rows showed duplicate October 3 dates, exposing that gap. Native inspection found mixed ISO strings and numeric/date-formatted values; the old server relied on `instanceof Date`, falling back to an unnormalized string for non-Date representations.
- Version 8 of the same Apps Script deployment uses normalized displayed-date lookup and stable ISO writes under one script lock. Every Done sends a complete snapshot to the existing date row; a new row is created only when that date is absent. It does not append a full existing journal snapshot to itself.
- Audit repairs: complete-snapshot and valid-date/rating validation, empty-token rejection, submission-ID-column-only lookup with date confirmation, restoring a missing backed-up row instead of falsely acknowledging it, formula-safe journal text, and collision-safe app revision IDs for same-millisecond edits. Existing local save gating, in-flight edit preservation, repeated-Done queue draining, read-only historical entries, and voice capture were reviewed; the voice implementation was not changed.
- Owner-only locked maintenance copied all five affected original rows to hidden `Duplicate Recovery 1791116085934`, retained the latest complete snapshot for each duplicated date, and removed three surplus main-sheet rows. All five recovery copies and 70 live content cells matched pre-repair values. All 128 historical date placements remained unchanged. Native table coverage is `Journal!A1:L136`.
- Fourteen mocked server/recovery tests and the full forty-test Xcode suite (including history/calendar UI) passed with no failures/skips/runtime warnings. Signed device build installed and launched; phone health confirmed zero pending entries, no local-save error, and all 128 imported historical dates retained.
- Live replay used the existing October 3 snapshot with five distinct IDs plus an exact retry: all replies identified row 135. Invalid date and wrong token were rejected. Final native readback confirmed one October 3 row, 135 unique dates total, and all ten displayed field values exactly matching the latest pre-repair snapshot (including clock text). The verification pass caught a test-fixture conversion of time fractions to numeric text; the fixture was corrected to replay the original displayed clock values, not native numeric fractions, and the original display was restored and verified. Only the two affected live row heights were fitted for readability after native visual inspection; no column widths or historical formatting were changed.

### October 3: cloud credential repair and live server receipts

- Owner supplied a replacement deployment URL and token. A Debug-only one-time `Library/Caches/JournalCloudSetup.json` import stores both in the existing device Keychain before sync begins, then deletes the transfer file. Credentials are never bundled or committed. The updated app built, installed, and launched on the phone; transfer-file removal was verified.
- Live authentication succeeded. The deployed Apps Script still returned `{ok:true,duplicate:true}` for retries and `{ok:true}` for new submissions. Both omitted the required date, stopping the queue even when the Sheet had received a row. Fixed both response paths in the owner's Apps Script editor and updated the same deployment to version 7, retaining existing permissions and URL.
- Non-writing replay of an existing submission verified a matching-date duplicate receipt. Eleven focused cloud/queue regression tests passed on iOS 26.5, with no failures or runtime warnings. Voice implementation was unchanged.
- Final native Sheet readback found all seven live dates in `Journal!A131:L137`, including October 2 and October 3 journal text. This confirms phone-to-Sheet delivery, not just a simulated network test; blank days remain blank rather than receiving invented text.
- Final phone health report at 02:23:53 UTC: zero pending entries, retry disabled, no local-save error, 135 entries including all 128 historical dates. The working OpenAI voice recorder was not changed.

### October 3: OpenAI voice and token diagnosis

- Screenshot confirmed an Apps Script `unauthorized` response, not a local-save problem. The phone token must match `SYNC_TOKEN` in the deployed script version. The owner was asked to copy it privately into Cloud backup; no authentication bypass or token exposure was added. Delivery remains unverified until the credential is corrected.
- `DailyEntryView` now uses `OpenAIVoiceInput` instead of Apple Speech. The owner explicitly approved reusing the existing OpenAI key. `RealtimeVoiceProtocol` uses a transcription-only WebSocket, 24 kHz mono PCM, `gpt-live-transcribe`, and manual turn commit; pauses do not stop recording.
- Stop/Done drains queued audio, waits for the final transcript, and has a bounded timeout. Late events stay attached to the original entry/section. Manual edits cancel the recording callback. Interruption stops capture; errors keep already transcribed text. Untranscribed audio is not saved for offline retry.
- A real synthetic speech test configured the session, received 17 live deltas, and recognized both phrases separated by three seconds of silence. Test script: `scripts/verify_realtime_voice.swift`; it prints metadata, not credentials/transcripts. Physical microphone/voice quality still needs user testing.
- Added tests for duplicate deltas, shorter finals, late events, no silence-triggered stop configuration, and microphone PCM conversion. Personal prompts and short status labels replace tutorial copy. API usage and audio transmission remain disclosed.
- Further removed cancellation on carousel-position changes: dismissing the keyboard may change scroll position during microphone startup. The recording remains bound to its starting field and date.
- Final unit suite passed 38 tests; the earlier full run's historical/calendar UI flow passed. The updated signed app could not yet be installed: CoreDevice reports the embedded development provisioning profile expired (`0xe8008011`); refreshing it reports Xcode has no Apple account. Xcode was opened to complete required components and restore signing setup. No app data was deleted.
- Final device-source compilation succeeded with signing disabled while Apple account setup is pending. This unsigned product is not installable. Xcode's Apple Accounts settings were checked directly and show only “Sign In…”. Its restored window also had an older exported project open under `outputs/MirrorJournal-iOS`; future builds must use the repository-root `MirrorJournal.xcodeproj`.
- October 3 follow-up: signing setup recovered; the final build compiled and installed on the iPhone. Local strict code-signature verification passed. The renewed profile expires October 11 at 01:47:49 UTC (October 10 evening in New York). CoreDevice launch was denied by iOS's security/trust gate; the owner was asked to trust the developer profile in Settings. Physical startup and microphone verification are pending that trust step.
- After the owner completed trust, physical launch succeeded and health confirmed OpenAI voice, 128 imported dates, and no save failure. Seven entries remain pending sync. Further microphone audit identified `.record` combined with `.duckOthers`; Apple's duckOthers documentation permits that option only with playAndRecord, playback, or multiRoute. Removed it from active and legacy voice setup to avoid the original OSStatus -50 path. Real microphone/transcription acceptance is still required.
- The microphone-corrected build installed, launched, and remained running. The owner then tested actual iPhone recording: one spoken sentence, a three-second pause, another sentence, and Stop. Their result was “Both sentences appear and stay.” This confirms the main physical voice flow; broader microphone routes/network interruptions remain outside that acceptance test. Google Sheet delivery remains pending token correction.

- `JournalPersistence`: visible save failure, retry, and boolean success used to gate Done/cloud upload. No swallowed journal-save errors.
- `CloudSyncCoordinator`: one shared queue for Done, app activation, and nightly work. Uploads immutable payloads; compares the current entry with the submitted payload before clearing pending status. A Done during an upload schedules another pass.
- `CloudSyncService`: HTTPS upload, strict matching-date acknowledgement, server rejection preservation. Missing receipt date is a failure.
- `CloudSettingsView` / `KeychainStore`: owner can configure the Apps Script URL and token; replacements update existing Keychain values rather than deleting them first.
- `NightlyBackup` / `AppRootView`: foreground 23:59 timer, OS-scheduled background refresh, and activation retries. Exact background execution time cannot be guaranteed by iOS.
- `OpenAIVoiceInput` / `RealtimeVoiceProtocol`: active voice implementation; microphone conversion, ordered audio sending, manual stop/finalization, transcript retention, and Keychain authentication. `LiveSpeechRecognizer` is legacy, no longer used by the UI; its helper tests remain as prior-regression coverage.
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
