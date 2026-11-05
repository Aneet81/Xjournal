# Architecture and file map

Core source audit: November 1, 2026; Supabase integration November 2 and single-day voice-memory additions and repeated-date/year-context repair November 3. [Requirements](../REQUIREMENTS.md) own intent; [Status](STATUS.md) owns verification and missing pieces. Paths below are relative to repository root. Historical implementations still compile but are not automatically reachable from the current tabs.

## Current flow

`MirrorJournalApp` opens the additive SwiftData schema → `AppRootView` owns persistence/cloud/voice coordinator → Let’s Talk starts `LiveVoiceSession` → incoming speaker fragments/audio persist locally → End confirms close → `VoiceJournalExtractor` extracts user facts → `VoiceOrganizationRecovery` atomically checkpoints independently validated sections + dated entry, with one final contribution receipt on completion → journal tab selects completed saved day → shared Sheets queue uploads snapshot.

On activation, pending real sessions recover before eligible completed-day reflection. Initial live context includes the last 12,000 characters of today's notes. Requested historical days use the separate authenticated Supabase reader described below. Runtime conversation and post-End extraction use distinct instructions.

## Active ownership

| Area | Files |
| --- | --- |
| Store opening/error retry, isolated UI fixtures, background task | `MirrorJournal/MirrorJournalApp.swift` |
| Tabs, archive startup, activation recovery/reflection, notification removal | `MirrorJournal/AppRootView.swift` |
| Round voice action, state/errors, settings navigation | `MirrorJournal/Features/Journal/LiveVoiceView.swift`, `JournalRecordButton.swift`; `Features/AI/ConnectionSettingsView.swift` |
| Live WebSocket, audio graph/queues, deadlines, silence policy | `MirrorJournal/Services/LiveVoiceSession.swift`, `ConversationGuideController.swift` |
| Spoken style/guide | `MirrorJournal/Resources/ConversationGuide.txt` (bundled; missing file fails visibly) |
| Capture persistence, close/process/recovery, daily reflection | `MirrorJournal/Services/VoiceJournalCoordinator.swift` |
| Section recovery, private diagnostics/checkpoints, chronological partial/final application | `MirrorJournal/Services/VoiceOrganizationRecovery.swift`; [contract](ORGANIZATION_RECOVERY.md) |
| Sentence-ID placement, original-text copying and extraction transport | `MirrorJournal/Services/JournalSentencePlacement.swift`, `VoiceJournalExtractor.swift`; `Services/JournalCategorizer.swift` is the unmounted legacy organizer |
| Sessions, fragments, receipts, atomic append/scalar update, schema | `MirrorJournal/Models/VoiceConversation.swift` |
| Diary, calendar, manual editing, past table | `MirrorJournal/Features/Journal/JournalView.swift`, `CalendarMonthView.swift` |
| Dates, ratings, numeric/time input | `MirrorJournal/Utilities/DateKeys.swift`, `DateEditPolicy.swift`, `RatingScale.swift`, `EntryValueFormatter.swift` |
| Local entries/findings/save retry | `MirrorJournal/Models/DailyEntry.swift`, `AIFinding.swift`; `Services/JournalPersistence.swift` |
| Reflection request and eligibility | `MirrorJournal/Services/OpenAIClient.swift`; `Utilities/AnalysisPolicy.swift`; `VoiceReflectionPolicy` in coordinator |
| Google snapshot/receipt queue and background request | `MirrorJournal/Services/CloudSyncService.swift`, `CloudSyncCoordinator.swift`, `NightlyBackup.swift`; [server contract](../GoogleAppsScript/README.md) |
| Keychain/configuration screens | `MirrorJournal/Services/KeychainStore.swift`; `Features/Journal/CloudSettingsView.swift`; `Features/AI/APIKeySheet.swift` (a pushed view despite its name) |
| Lock Screen lifecycle/widget/End action | `MirrorJournal/Services/JournalVoiceActivity.swift`; `JournalActivityShared/JournalVoiceAttributes.swift`; `MirrorJournalLiveActivity/JournalVoiceWidget.swift`; `Config/*.plist` |
| Archive import and content-free diagnostics | `MirrorJournal/Services/JournalArchiveImporter.swift`, `DebugHealthReport.swift`; `scripts/verify_archive.py` |
| Reviewed historical DOCX import | `scripts/extract_journal_documents.py` preserves dated cells plus a private pending/source manifest; `MirrorJournal/Services/HistoricalJournalImporter.swift` validates full expected/desired snapshots in an isolated context. Debug-only startup reads `Library/Caches/JournalDocumentImport.json`, saves atomically, writes a content-free import report, then deletes the transfer. No new model or package. |

## Data and boundaries

- `DailyEntry`: unique day key, nine text fields + optional rating, import metadata, update revision and sync state. `AIFinding`: separate reflection payload and source timestamp.
- `VoiceConversation`: pinned day, local UUID/remote ID, close/applied state, duration, audio filename, optional recovered words. `isJournalSession` defaults false for migration; new normal talks explicitly set true. Recovery/reflection exclude old unmarked development talks.
- `VoiceTranscriptFragment`: unique session/event key, speaker, exact received text, sequence and optional audio timestamps. `VoiceJournalContribution`: one immutable receipt per session, extracted sections/evidence and user words. `DailyJournalProjection` in the existing receipt JSON recomposes reflective additions by session start/UUID, keeps the latest chronological scalar, and checkpoints manual edits/clears without changing the SwiftData schema. The receipt, daily update and applied marker save together. This is session-level receipt with optional per-section quote/fragment-ID provenance in its JSON. Recovered audio is explicitly labelled; no fabricated fragment references or complete heard/unheard playback history. Older receipt JSON decodes without a schema change.
- Raw microphone CAFs live under private Application Support/LiveVoiceAudio. SwiftData stores transcripts; Keychain stores API/sync secrets. Approved real-journal text backup is now implemented through Supabase, gated by owner sign-in and first-upload approval; no cloud audio. Eligible new recordings follow the interrupted-call two-day fallback below; transcripts have no automatic expiry.
- Live: direct URLSession WebSocket `/v1/live/sessions`, `gpt-live-1`, masculine `meridian`, `store:false`, 24 kHz mono PCM16. Standard input path by default: a physical probe found VoiceProcessingIO produced zero frames. Muted capture mixer keeps input active; ordered playback has 200 ms warmup/250 ms short-output release. Do not blindly re-enable voice processing.
- A microphone watchdog, bounded queues, session-generation guards and close deadline expose failures. Audio interruptions fail the talk; no silent auto-restart. Active listening survives lock/background; connecting is canceled on background. Silence policy sends one nudge after five quiet seconds, rearmed by user transcript; a periodic guide controller also counts speaker exchanges (not deltas), ignores duplicate/stale fragments and sends `session.instructions.append` after three exchanges during a quiet gap. It is not semantic topic classification; model compliance still needs conversation acceptance. End binds finalization to its captured session and blocks a new Start until complete.
- Extraction: Responses `gpt-4o-mini`, strict ten-field sentence-placement JSON, original user text copied by app, 90-second timeout per chunk, 8,000 output tokens, `store:false`. User words split into consecutive <=3,000-character chunks without dropping characters; context is capped at 6,000. Number original sentences per chunk; AI selects IDs for reflective sections and explicit scalar values with source IDs. Do not request generated prose/evidence quotes. Validate selected IDs independently. Save accepted parts chronologically, preserve repetitions/latest explicit scalar and manual edits, then retry unresolved fields only. Existing `JournalRecordingDraft.proposal` JSON holds private attempt/checkpoint data; optional receipt JSON holds stable operations when complete. No model/schema changes. Raw data stays intact. [Recovery and limits](ORGANIZATION_RECOVERY.md). Legacy recorder's 30,000-character limit does not apply.
- Reflection: Responses `gpt-5-mini`, current entry + up to seven earlier nonempty entries, `store:false`. One eligible completed day per activation pass, not a guaranteed midnight or weekly job. Stale completed-day findings have an explicit refresh inside the existing disclosure; compare source revision again after the request before updating the one finding. Failure preserves the prior result.
- App minimum iOS 17; on-device saved-audio recovery uses iOS 26 SpeechAnalyzer assets. No Apple Intelligence requirement. Supabase uses the pinned official Swift package; audio remains native. Project Swift language setting is 5.0; installed compiler version is a separate environment fact.

## Supabase

`SupabaseBackup.swift` owns owner Auth/Keychain, approval-gated cloud snapshots and revision receipts; `SupabaseSnapshots.swift` maps the five active record types and atomic missing-only local restore; `SupabaseSettingsView.swift` is a pushed settings route. Cloud records use six owner-scoped tables with JSONB payloads, stable keys, composite parent constraints and invoker CAS RPC. Local SwiftData schema and the independent Sheets queue are unchanged. See [schema, configuration and privacy](SUPABASE.md). New reflection requests/UI use only Health, Wealth, Mood and Time; legacy extra model properties remain for lossless local compatibility.

## Single-day live memory

`MemoryDateResolver.swift` resolves explicit/local-relative dates; `DayMemory.swift` owns full five-source retrieval, source attribution and one-day per-call cache; `DayMemoryAnswerer.swift` selects and validates exact quotes using the existing mini model. `LiveVoiceSession` handles client delegation asynchronously and sends bounded thinking/commentary context. `SupabaseBackup.readDayMemory` uses the existing authenticated SDK client and RLS with SELECT only. `VoiceJournalCoordinator` wires it without a UI change and passes the pinned date to extraction. [Flow, privacy and limits](DAY_MEMORY.md).

## Retained legacy paths

[Unused-code audit and removal boundaries](CODE_CLEANUP_AUDIT.md) identifies the unmounted screens, shared active helpers and data compatibility that must survive cleanup. The November 5 first batch removed only DailyEntryView, EntryField and HistoricalEntrySheet; shared services and data models remain.

`OpenAIVoiceInput`/`RealtimeVoiceProtocol`: retained former per-card OpenAI dictation services; their old DailyEntryView/EntryField UI was removed in the first cleanup batch. `JournalRecordingView` + `NativeJournalRecorder`/`JournalCategorizer` + `JournalRecordingDraft`: former on-device whole-day record/review/Done, including explicit audio recovery. The current organization recovery reuses its existing draft model as a private checkpoint ledger; its legacy view remains unmounted. The former HistoricalEntrySheet popup reader was removed; current JournalView reads dates inline. `AIView`: former manual Analyze today tab. `LiveSpeechRecognizer`: earlier Apple Speech path. None is mounted by the current AppRootView; retain models/recovery helpers for migration and avoid assuming filenames mean active UI.

These legacy behaviors and acceptance records are preserved in [History](history/README.md). Do not delete them or expose a mode picker as part of documentation maintenance.

Conversation steering uses the documented [Live instructions append event](https://developers.openai.com/api/docs/guides/live-delegation#send-the-right-kind-of-update); append acceptance is not proof of spoken behavior.

Explicit full-section reading: `Services/DayMemoryReadout.swift` resolves reading intent/section focus and hands complete original cached field text to the existing Live session. `SingleDayMemory` skips quote selection for that request; `LiveVoiceSession` uses instructions rather than paraphrasing commentary. All speech remains GPT. Normal memory answers retain the existing quote-selection path. No storage/schema or audio-capture changes.

Daily cloud dialogue: `daily_conversations` derives one owner/date record with sessions and complete user/GPT turns from the existing capture ledger. The upload RPC refreshes touched days within the same bounded transaction. [Backend contract](SUPABASE.md#daily-conversation-records) owns ordering, completeness and retry details. Historical voice retrieval still reads original sources, now assembling turns in the same audio-time order; there is no additional lookup or UI.

Staged turn-based path (off by default): `Services/ConversationTurnCapture.swift` owns provisional speaker-run assembly, atomic local checkpoints/outbox, receipt/status and crash reopening. Coordinator forwards new-session captions/playback and attempts 30-second/End checkpoints; Supabase owns authenticated RPC transport. Existing settings render staged per-turn status/retry. Pending SQL adds session-scoped revision checks in the existing daily table and a legacy-refresh preservation trigger. No SwiftData schema, voice provider, historical reader or extraction change. [Contract and activation limits](TURN_CAPTURE_STAGE.md).

## Interrupted-call audio recovery

`AudioRecoveryLedger.swift` stores private atomic recovery state/attempts separately from SwiftData captions and organization checkpoints. Coordinator starts the existing `SavedAudioTranscriber` after interrupted capture stops, uses a bounded UIKit background assertion, resumes queued work on activation and leaves recognition failures for explicit retry. Existing whole-file microphone transcription is reused: no reliable gap alignment or speaker separation is invented. Exact matches keep captions; differences require review. Explicit source selection cannot rewrite committed/partially organized sources. Reruns retain prior attempts and never automatically replace accepted text.

Only recordings registered at new capture start enter the 48-hour expiry policy, timed from stop. Expiry also requires resolved recovery and a completed journal; legacy and unresolved files remain held with a visible warning. Foreground maintenance is best effort, not an exact background deletion timer. No existing recordings or database records are deleted by the upgrade. The ledger remains local-only, and original captions retain their speaker labels. [Scope and verification](INTERRUPTION_RECOVERY.md).

Daily caption read/restore bridge: `DailyConversationSource.swift` validates exact v2 proofs and `DailyConversationBridge.swift` rejects contradictory legacy inputs. Reader tables include daily dialogue separately from legacy upload tables. Missing-only restore checks every existing local identity, including non-uploadable development records. Conversation/receipt metadata remains separate and mutable; original fragment rows and default-off activation are retained until hosted/device/catch-up gates pass. [Stage scope](CHECKPOINT_SAFETY_STAGE.md).

Staged caption projection recovery: `VoiceConversationStore.materialize` atomically inserts missing immutable `TurnPiece` sources with original IDs/sequences/timestamps and the matching counter. Coordinator invokes it before later captions, End, recovery and organization. Existing differences/organized-source gaps are held with a persistent per-session retry/review warning. A rolled-back empty context is not retried as if it still contained the missing insert. Non-staged capture retains its existing direct insert path.
