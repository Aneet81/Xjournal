# Unused-code audit

Read-only source audit, November 5, 2026. No app code was removed or rewritten. [Architecture](ARCHITECTURE.md) owns the active file map; [Status](STATUS.md) owns verification. Owner requested identification before deletion.

## What the app actually opens

`MirrorJournalApp` → `AppRootView` → `LiveVoiceView` and `JournalView`. Settings routes open `ConnectionSettingsView`, `APIKeySheet`, `SupabaseSettingsView` and `CloudSettingsView`. Old screens listed below have no constructor/navigation references from this active tree. The project uses synchronized source groups, so unreachable files still compile into the target.

## Removal candidates

| Code | Evidence and cleanup boundary |
| --- | --- |
| `Features/Journal/DailyEntryView.swift` | Unmounted old card/carousel screen. No external app/test constructor references. Retire the whole screen. |
| `Features/Journal/EntryField.swift` | Referenced only by DailyEntryView. Includes the old `prompt` and `supportsVoice` properties discussed by the owner. Retire with that screen. |
| `Features/Journal/JournalRecordingView.swift` | Unmounted on-device record/review/Done flow, including its private OrganizationField. No active navigation/test references. |
| `Features/Journal/HistoricalEntrySheet.swift` | Unmounted popup day reader; current JournalView reads days inline. No active constructor/test references. |
| `Features/AI/AIView.swift` | Unmounted old manual Analyze today tab and FindingCard. **Currently has an owner/unrelated uncommitted edit. Do not delete/overwrite or include that edit in a cleanup commit without resolving it.** Current four-pillar reflection lives in JournalView/coordinator. |
| `Services/OpenAIVoiceInput.swift` — class only | Old per-card WebSocket recorder used only by DailyEntryView. **Keep/move VoicePCMConverter and VoiceInputError: LiveVoiceSession uses both. Do not delete this whole file first.** |
| `Services/RealtimeVoiceProtocol.swift` | Old dictation configuration/RealtimeTranscript used only by OpenAIVoiceInput and its tests. Retire after old recorder removal. Keep/move the unrelated active PCM converter test in RealtimeTranscriptTests. |
| `Services/LiveSpeechRecognizer.swift` | Earlier Apple Speech recognizer has no app callers. SpeechSessionTranscript/TranscriptAccumulator/SpeechAudioRelay are now test-only legacy helpers. Retire old helpers/tests together; keep unrelated ReliabilityTests. |
| `Services/NativeJournalRecorder.swift` — recorder/writer only | NativeJournalRecorder is used only by the unmounted review screen; JournalAudioWriter only by that recorder. **Keep/move JournalTranscriptSegments: SavedAudioTranscriber uses it for current interrupted-audio recovery.** |
| `Services/JournalCategorizer.swift` | Old exact-quote organizer is called only by JournalRecordingView and an unreachable debug helper. Retire it with those callers and its old provider-specific tests. The current organizer is JournalSentencePlacement + VoiceJournalExtractor. |
| `DebugHealthReport.checkSyntheticOrganization` / `writeSpeechCompatibility` | Declarations have no callers in repository app/tests. First retains old categorizer; second is unused compatibility diagnostics. Remove these methods, not active content-free health export. |
| `JournalRecordingCommit` in `Models/JournalRecordingDraft.swift` | Old review/Done commit helper called only by JournalRecordingView and its tests. Candidate after old review removal. **Keep the draft model, JournalOrganization/Item and JournalRecordingError.** |
| `AnalysisPolicy.hasFindingToday` | Only old AIView and its tests use this method. Remove after resolving AIView edit. Keep minimumWordCount/wordCount/isReady; current reflection uses them. |

The first ten rows cover roughly 1,850 existing lines, including shared helpers that must be retained; this is not a claim that every one of those lines can be deleted.

## Keep: active, compatibility, or intentionally staged

- `JournalRecordingDraft` and all existing SwiftData fields: active organization recovery uses its proposal checkpoint; the type is in VoiceDatabase.schema. Stored draft/audio fields cannot be removed casually.
- JournalOrganization/Item/JournalRecordingError and receipt provenance: active sentence placement, recovery and snapshots depend on these types. Locally copied provenance is not the rejected model-generated quote workflow.
- `SavedAudioTranscriber`, `JournalTranscriptSegments`, VoicePCMConverter, VoiceInputError: current failure recovery/live audio dependencies.
- `AIFinding`/FindingPayload legacy extra fields: retain for existing stored records and compatibility. Only Health/Wealth/Mood/Time are current findings; hiding old fields does not prove safe schema removal.
- `NotificationScheduler.disableReminders`: actively removes reminders from earlier installs; it is not obsolete scheduling code.
- Supabase auth/backup/restore, original dialogue records, date-memory/readback, stable append receipts/projection, archive importers and private backups.
- Sheets code: intentionally paused, not abandoned; owner can resume.
- ConversationTurnCapture and related staging/migration/tests: intentionally staged by the owner, not dead code. No migration/cutover as part of cleanup.
- Active debug health/microphone/day-memory probes and isolated UI fixtures: reachable opt-in diagnostics, not automatically legacy. App/widget roots and resource loading need manual inspection; a simple reference-count script misses annotated declarations and runtime roots.

## Test/config follow-through for later cleanup

- Retire tests solely for deleted recorder/categorizer/commit paths. Preserve/move mixed-file PCM conversion, saved-audio segment, persistence/schema upgrade, date guards, current extraction/retry, live audio and sync tests. Do not delete entire mixed test files just to make a cleanup build pass.
- Do not remove Info.plist speech permission/configuration entries based on filenames alone. Their need under current saved-audio recovery must be verified before removal.
- After an approved batch: check deleted-symbol references, compile the existing project, run focused current audio/recovery/storage/organization/memory/sync regressions and UI navigation checks. Verify no store/schema changes. Physical voice/recovery acceptance is separate from compilation.

## Limits

This is static source/caller inspection, not a compiler-enforced whole-program dead-code proof. No app build, phone install, database change, real-session reprocessing or deletion was performed. No personal data or credentials were inspected. The AIView working-tree edit was left untouched. Actual cleanup and post-removal verification remain to be done after owner review.
