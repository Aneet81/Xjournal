# Journal Voice

Journal Voice is a private SwiftUI journal for recording a day one card at a time, seeing calendar ratings, and reviewing AI findings. Journal entries are stored locally with SwiftData. A token-protected Google Apps Script can back up completed entries to the owner's private Google Sheet.

## Main flows

- **Journal:** choose today or yesterday, move through the ten-card vertical carousel, and tap Done to save and sync.
- **Voice capture:** Apple Speech transcribes live into the five text cards and keeps previously captured text.
- **Calendar:** ratings color completed dates; today opens at the rating card.
- **AI Findings:** selected journal periods can be sent to OpenAI for pattern analysis.
- **History:** entries older than yesterday are readable but cannot be edited.

## Feature map

| Area | Main files |
| --- | --- |
| App tabs and launch configuration | `MirrorJournal/AppRootView.swift` |
| Calendar and date selection | `Features/Journal/CalendarMonthView.swift`, `JournalView.swift` |
| Ten-card carousel and input controls | `Features/Journal/DailyEntryView.swift`, `EntryField.swift` |
| Voice transcription | `Services/LiveSpeechRecognizer.swift` |
| Local journal model | `Models/DailyEntry.swift` |
| Google Sheet backup | `Services/CloudSyncService.swift`, `Services/KeychainStore.swift` |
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
