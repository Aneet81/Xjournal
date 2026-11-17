**Document purpose:** Historical reference: preserves pre-consolidation project overview and former application flows. The original body below is retained as evidence, not current instructions; begin new work with the repository-root AGENTS.md.

# Journal Voice

Journal Voice is a private SwiftUI journal for recording a day one card at a time, seeing calendar ratings, and reviewing AI findings. Journal entries are stored locally with SwiftData. A token-protected Google Apps Script can back up completed entries to the owner's private Google Sheet.

Open `MirrorJournal.xcodeproj` at the repository root in Xcode. The ignored `outputs/MirrorJournal-iOS` folder is an old export and does not contain ongoing repairs. iPhone installs also require an active Apple account and valid provisioning profile in Xcode.

## Main flows

- **Talk about my day (iOS 26):** record the whole day with Apple's on-device English SpeechTranscriber; pause/resume explicitly. Stop organizes the transcript with `gpt-4o-mini`, then review and Done saves once to the pinned date and queues Sheets sync. First use downloads Apple's speech model. Original words/audio and unfinished drafts stay local; missing sections never clear saved values. Cards remain available.
- **Journal:** choose today or yesterday, move through the ten-card vertical carousel, and tap Done to save and sync.
- **Voice capture:** OpenAI transcribes into the five text cards using the owner's Keychain key. Recording stays open across pauses; Stop/Done waits for final words. API charges apply.
- **Calendar:** ratings color completed dates; tap any recorded date, including today, to read its full day together. Read whole day also opens this reader; editable dates offer Rate day. The Today shortcut still goes to the rating card.
- **Audio recovery:** after stopping, choose Retry transcription from audio in Local audio backup. Recovery runs on-device and stages the result for review. Only Replace draft with recovered words changes the draft; Done is still needed to commit the day. Source audio and existing draft words remain untouched on failure or cancellation.
- **AI Findings:** today's entry and up to seven earlier entries can be sent to OpenAI for pattern analysis.
- **History:** entries older than yesterday are readable but cannot be edited.

## Feature map

| Area | Main files |
| --- | --- |
| App tabs and launch configuration | `MirrorJournal/AppRootView.swift` |
| Calendar and date selection | `Features/Journal/CalendarMonthView.swift`, `JournalView.swift` |
| Ten-card carousel and input controls | `Features/Journal/DailyEntryView.swift`, `EntryField.swift` |
| Voice transcription | `Services/OpenAIVoiceInput.swift`, `Services/RealtimeVoiceProtocol.swift` |
| Whole-day recording, local drafts, review, atomic apply | `Services/NativeJournalRecorder.swift`, `Services/JournalCategorizer.swift`, `Models/JournalRecordingDraft.swift`, `Features/Journal/JournalRecordingView.swift` |
| Local journal model | `Models/DailyEntry.swift` |
| Google Sheet backup | `Services/CloudSyncService.swift`, `Services/KeychainStore.swift` |
| Google server: one row per day and duplicate recovery | `GoogleAppsScript/JournalSync.gs`, `RepairDuplicateDates.gs` |
| Shared sync queue and nightly retry | `Services/CloudSyncCoordinator.swift`, `Services/NightlyBackup.swift` |
| Local save errors and retry | `Services/JournalPersistence.swift` |
| Private historical import | `Services/JournalArchiveImporter.swift`, `scripts/verify_archive.py` |
| AI analysis | `Features/AI/AIView.swift`, `Services/OpenAIClient.swift` |
| Editing rules and formatting | `Utilities/DateEditPolicy.swift`, `EntryValueFormatter.swift` |
| Behavior tests | `MirrorJournalTests/` |

## Security

API keys and sync tokens belong in Keychain or local environment variables. Never commit `.env.local`, `work/`, `outputs/`, Xcode user data, or derived build files. These paths are ignored by Git.

## Working on one section

Before changing a feature, find its row in the feature map and inspect that file's history:

```sh
git log --oneline -- MirrorJournal/Features/Journal/DailyEntryView.swift
git diff
```

After a tested change, commit only the related files with a clear message. Example:

```sh
git add MirrorJournal/Features/Journal/DailyEntryView.swift
git commit -m "Improve journal carousel scrolling"
```

This keeps the reason and history of each section easy to recover.

## Reliability checks

`MirrorJournalUnitTests` is a unit-only scheme for running isolated storage/network/date tests without provisioning a separate UI runner. For physical devices use the app's existing development team. The default scheme also includes simulator UI tests. The whole-day flow has no live microphone test automation: acceptance still requires speaking, pausing, resuming and stopping on the real phone. Audio export and on-device retranscription are available. The 51-test device suite includes source-path validation, missing-source rejection, complete file conversion and source-byte preservation; actual recovery accuracy still needs a real-recording acceptance check.

The default Xcode test suite includes an isolated simulator UI flow for rating persistence, historical reading, and cloud settings. Its synthetic database is separate from the ordinary journal database and fixture support is compiled only for Debug simulators. Live AI testing is opt-in with the `MirrorJournal-LiveAI` scheme and requires a key already provisioned in the simulator Keychain. It sends synthetic text and incurs an API charge.

`scripts/verify_archive.py <source.docx> <private-archive.json>` compares every source cell and date placement without printing journal text. The private archive is intentionally absent from GitHub.

Background backup requests 11:59 PM as the earliest start. iOS decides whether and when background work runs. Done and app activation also drain pending entries, with only matching-date receipts marking an unchanged snapshot synced.

Google backup stores one complete snapshot per ISO date, not one row per Done tap. The existing row is updated; a row is created only if the date does not exist. Earlier app text is already present in the snapshot, so the server must not append that same text again. See `GoogleAppsScript/README.md` for server tests and safe deployment/recovery steps.
