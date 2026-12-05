# Architecture and file map

**Document purpose:** Explains how the application currently works: responsibilities, dependencies, data flow, storage, and service boundaries. Use Architecture follow-up for remaining proposals and Status for delivery evidence.

The structure below includes the workflow ownership changes from November 16. See [Status](STATUS.md#current-delivery-baseline) for current integration, installation and physical acceptance. [Requirements](../REQUIREMENTS.md) own intent. Paths below are relative to repository root. Unused historical screens/clients are removed; stored models and recovery readers remain compatible.


## System context and dependency direction

The inactive [Responses sideband foundation](DURABLE_JOURNAL_SERVICES.md#responses-delegation-foundation-inactive) extends the existing Node call supervisor through a trusted constructor dependency. Its ordinary entry point leaves client delegation and lifecycle-only sideband handling unchanged; an optional exact-session stage-four pilot selector is deployed and disabled outside approved synthetic tests. Stage three's isolated `createGetDayResponsesBackend` registers exactly one daily-record tool over a service-only SQL reader, with no new table or stored tool history. Real local database tests exercise retrieval, account isolation and late-result rejection. Ordinary native behavior is unchanged; the bounded pilot delivery, scoped spoken acceptance and completed watchdog proof are recorded in [Status](STATUS.md#responses-voice-pilot-preparation).

The temporary `pilot-worker-parent.mjs` created one unchanged voice-service child solely for the completed guarded watchdog test. The running image is restored to its original direct start and has no temporary parent; default Docker/start code is unchanged. [Exact test/restoration evidence](STAGE_FOUR_COMPLETION_TEST.md#completed-watchdog-takeover-and-restoration) retains the additional approval and rollback order for future separately authorized maintenance. It added no service, dependency, model request, tool or storage.

This is a local-first native application with supporting services. The Swift files below are responsibility boundaries within one app module, not separately enforced packages. `JournalAppRuntime`, owned by `MirrorJournalApp`, is the composition/lifecycle root; SwiftData models and durable recovery files are shared by coordinators. UI, orchestration and storage are therefore not fully independent layers. No framework migration is implied by this map.

```mermaid
flowchart LR
  User[Journal user] --> App[SELF TALK iOS app]
  App --> Local[SwiftData and protected local files]
  App --> Auth[Supabase Auth]
  App --> DB[Supabase Postgres: RLS and RPCs]
  App --> Services[Authenticated Supabase Talk and journal AI]
  Services --> AI[OpenAI Live and Responses]
  App -.->|configured authenticated route| Gateway[Node Live and Responses gateway]
  Gateway -.-> AI
  Gateway -.-> Auth
  Gateway -.-> Control[Local SQLite admission controls]
  Cron[Scheduled HWMT worker] --> DB
  Cron --> AI
  Admin[Restricted account dashboard] --> Auth
  Admin --> DB
```

Dashed gateway edges are implemented but require hosted activation/configuration. The HWMT worker is a separate service, not the client gateway. The web dashboard reads only the signed-in account’s cloud metadata and cannot substitute for phone-local recovery. Its candidate `admin/app.js` uses a separate `is_legacy_dashboard_user` gate retaining its old restricted audience; this is not an operator role or an implemented operator console. Hosted deployment may still use the older shared gate until the approved rollout. Deployment evidence and unknowns live in [Status](STATUS.md#current-delivery-baseline) and [the ordered follow-up](ARCHITECTURE_FOLLOW_UP.md).

| Responsibility | Entry points and dependencies | Boundary to preserve |
| --- | --- | --- |
| Startup/UI/lifecycle | `MirrorJournalApp`, `JournalAppRuntime`, `WorkflowExecution`, `AppRootView`, journal/settings views | Opens the existing store, wires owner/consent/services, resumes pending work; tab navigation is not the durability trigger. |
| Live interaction | `LiveVoiceSession`, `LiveVoiceAudio`, `VoiceRecallCoordinator`, `VoiceLookupDelivery` | MainActor session/UI state; serial audio hardware executor; recall delivery cannot replace source capture. |
| Session orchestration | `SessionCompletionWorkflow.run`, `VoiceJournalCoordinator`, `ConversationTurnCapture.sync`, `SessionTranscript` | Frozen session identity/day/revision and exact acknowledgment precede organization. |
| Organized data | `FullTranscriptOrganizer`, `VoiceOrganizationRecovery.applyFull`, `JournalPersistence` | User narrative differs from both-speaker source; receipt prevents duplicate application. |
| Manual/typed data | `TypedJournalOrganization`, `JournalOrganizationService`, `DailyEntry`, `DateEditPolicy` | Original Journal additions and pending job save first; `originalTypedSourcesData` survives organization and cloud roundtrip. Other manual fields retain their existing path; protect intervening manual edits. |
| Cloud ownership/recovery | `SupabaseAccountSession`, `CloudJournalReader`, `CloudCheckpointSync`, `CloudSnapshotStore`, `SupabaseBackup` façade, existing snapshot codecs | Owner/generation guards around asynchronous work; restore does not prove recovery-file/audio coverage. |
| AI access | `AISharingConsent`, `AIUsageTransport`, `AIRequestGateway`, `LiveAuthorizationRenewal` | Permission and account validity at dispatch/delivery; Release has no personal-key fallback. |
| Context and findings | `PersonalProfileStore`, `SingleDayMemory`, `HWMTAnalysis`, `hwmt-runner` | Context is attributed evidence, not new journal facts; local/server analysis ownership remains explicit. |

## Unified journal setup

The [internal phone acceptance build](STAGE_FIVE_ACCEPTANCE_ROLLOUT.md) extends the existing explicit pilot launch fixture to a signed device app only with an opt-in build flag, default off. It changes no backend route or authorization; ordinary launches remain client mode. General account-cohort Responses negotiation is not implemented by this fixture. Hosted deployment/activation and wider rollout remain separate gates in [Status](STATUS.md#stage-five-acceptance-preparation).

`AISharingConsentView` presents one disclosure, existing-record preview and local clock. `SupabaseBackup.enableJournalServices` coordinates the existing owner-checked schedule RPC, protected local permission and cloud enrollment. The accepted-disclosure marker survives interrupted setup without prematurely admitting phone AI. `stopJournalAI` invalidates local permission first and retains a server-withdrawal retry across reopen. The signed-in account’s combined consent gates snapshot, checkpoint, profile and layout uploads. A paused upload queue can resume only with valid combined consent. Withdrawal stops new phone AI and uploads immediately and queues server disable after any in-flight schedule enable. Existing records and read access remain intact. [Behavior and tests](AI_SHARING_CONSENT.md).

## Workflow ownership after restructuring

```mermaid
flowchart TD
  App[MirrorJournalApp] --> Runtime[JournalAppRuntime]
  UI[AppRootView and Journal views] --> Runtime
  Runtime --> Voice[VoiceJournalCoordinator: active Talk and recovery admission]
  Runtime --> Typed[TypedJournalOrganization: durable typed jobs]
  Runtime --> Organizer[JournalOrganizationService: shared dispatch and typed admission]
  Voice --> Completion[SessionCompletionWorkflow]
  Completion --> Capture[ConversationTurnCapture: durable source outbox]
  Completion --> Ledger[AudioRecoveryLedger]
  Completion --> Apply[VoiceOrganizationRecovery: atomic journal application]
  Runtime --> Cloud[SupabaseBackup: presentation and operation serialization]
  Cloud --> Authority[SupabaseAccountSession]
  Cloud --> Reader[CloudJournalReader]
  Cloud --> Checkpoints[CloudCheckpointSync]
  Cloud --> Snapshots[CloudSnapshotStore]
  Reader --> Authority
  Checkpoints --> Authority
  Snapshots --> Authority
```

Runtime bootstrap is shared, retryable and cancellation-aware. Foreground owns imports and recovery; background runs the existing HWMT/backup scope without enrolling new profile decisions or newly attached contribution receipts. Foreground/background passes admitted by WorkflowExecution.perform coalesce; startup recovery and consent-triggered typed pumping remain protected by their service-level guards. Preview and synthetic startup retain their isolation.

The cloud façade remains the observable Settings/API surface and serializes user-visible operations. Account identity/generation mutations belong to the account component. The reader has no SwiftData context or restore/upload entry point. Checkpoint transport owns retirement identities and validates source revisions; the existing capture outbox still owns durable retry state. Snapshot storage owns selection, receipt encoding/keying, remote snapshot fetching and replayable journal/profile application. HWMT schedule orchestration remains in the façade because its approval/receipt handover is an existing cohesive boundary.

Session completion owns the freeze/acknowledgment/result/application sequence; it reports phases to the voice presenter without owning audio hardware or navigation. Typed work no longer calls a voice organizer method. Runtime supplies one shared organizer, and voice admission observes typed activity. Journal views request the runtime's queue pump instead of duplicating its dependency wiring. Existing consent, owner and manual-edit checks remain in their original admission/application paths.

Compiler-enforced boundaries are private state, immutable dependencies, `private(set)` authority and MainActor isolation. This is still one native module: the Supabase SDK remains accessible internally, so read-only transport behavior is source-reviewed rather than a separate sandbox. No package, event bus, generic repository layer or wholesale actor migration was added. Existing Live/recall/audio, profile, HWMT, manual-edit policies, widget, gateway, worker and dashboard boundaries remain intact. [Stage evidence](WORKFLOW_IMPLEMENTATION.md).

## Durable data and state transitions

These are conceptual workflow states derived from the implementation, not a new enum or proposed protocol. Detailed recovery contracts remain in their owning documents.

```mermaid
flowchart TD
  Talk[Talk captures both speakers] --> Source[Local source and checkpoint evidence]
  Source --> Close[End or interruption freezes session revision]
  Close --> Ack{Exact source revision acknowledged?}
  Ack -->|No| Wait[Retain source; wait or retry]
  Wait --> Ack
  Ack -->|Yes, owner and recovery gates valid| Organize[Organize full transcript]
  Organize --> Persist[Save journal fields and session receipt]
  Persist --> Backup[Request journal and receipt cloud backup]
  Source -->|conflicting or incomplete evidence| Hold[Explicit review hold]
  Typed[Typed addition] --> Job[Save original and embedded pending job]
  Job -->|idle, permitted, eligible| OrganizeTyped[Organize typed addition]
  OrganizeTyped --> Protected[Apply with manual-edit generation checks]
```

| Durable boundary | Authority and failure semantics | Source/contract |
| --- | --- | --- |
| Source captured | Received user and assistant text is source evidence; failed persistence has separate retry evidence. Historical lookup does not end capture. | `VoiceConversationStore`, `LegacyCaptionRecovery`; [capture](TURN_CAPTURE_STAGE.md) |
| Closed source pending acknowledgment | Local save is not cloud acknowledgment. Lost/stale acknowledgments must not permit a newer revision to organize or an older retry to replace it. | `ConversationTurnCapture.sync`; [organization](ORGANIZATION_RECOVERY.md) |
| Organization result/apply | Recovery ledger and SwiftData are separate stores. Journal/receipt/application marker commit together in SwiftData; the entire network/ledger/database sequence is not one transaction. | `AudioRecoveryLedger`, `VoiceOrganizationRecovery.applyFull`; [source choice](INTERRUPTION_RECOVERY.md) |
| Applied locally, backup pending | A journal shown on the phone may still lack its cloud receipt. Backup resumes independently of navigation; original evidence remains protected. | `VoiceJournalCoordinator` completion callback, `SupabaseBackup.sync` |
| Restored/review held | Compact cloud copies do not contain every local recovery decision or audio file. Missing/ambiguous proof is held rather than guessed or reapplied. | [current capture/restore](TURN_CAPTURE_STAGE.md), [historical server recovery](SERVER_CHECKPOINT_RECOVERY.md), [profile backup](PROFILE_BACKUP.md) |

Cloud relationships are specified in [Supabase](SUPABASE.md): owner-scoped journal days and session sources are separate entities; `session_contributions` connects applied session evidence to a day. Scheduled jobs and sources have their own relationships. JSON references and local files are not automatically foreign keys. A table does not need artificial children to justify its existence.

Local audio, retry/proof files, profile caches and database rows have different backup and retention coverage. Uninstall is not cloud deletion; local-only data may be lost. See [privacy/backup](PRIVACY_BACKUP.md), [entry deletion](ENTRY_DELETION.md) and [device policy](DEVICE_UPDATE_POLICY.md). Never infer complete recovery from one successful journal upload.

## Concurrency, trust and configuration

Most native coordination is MainActor-isolated, including `VoiceJournalCoordinator`, `SupabaseBackup` and `ConversationTurnCapture`. Suspension points still admit owner changes, new revisions and cancellation. Generation/identity checks are correctness boundaries, not redundant checks. Audio hardware is serialized off the UI thread; bulk recovery hashing and usage writes have separate workers. This reduces particular stalls, not every possible main-thread cost.

The product serves private user accounts; “owner” below means the user owning a record, not a hard-coded person. Phone Auth and RLS govern cloud data; local account binding prevents attaching retained data to a different owner. The account-entry candidate hides journal tabs and wake editing/writes on explicit sign-out. The same cached SDK identity and bound local-store marker permit offline local access; first accepted account access binds that store before backup approval. The native app retains one account per installation and refuses a different account rather than mixing stores. Full same-phone switching and physical acceptance remain open. AI consent is separate from account access and backup permission. `AIRequestGateway.credential()` requires the configured signed-in server route in every build. Personal Keychain provider access is removed. The gateway's shared SQLite controls coordinate one host/filesystem; they are neither multi-host global quotas nor an actual billing ledger. Secrets belong outside source and logs. [Credential contract](OPENAI_CREDENTIAL_CHECKPOINT.md), [consent](AI_SHARING_CONSENT.md), [gateway](../server/live-gateway/README.md).

## How to use this map

[AGENTS.md](../AGENTS.md) owns work/approval rules; [engineering principles](../ENGINEERING_PRINCIPLES.md) own judgment; [Requirements](../REQUIREMENTS.md) own intended behavior; [Decisions](DECISIONS.md) own rationale. This file owns implemented structure and links to detailed contracts. [Verification](VERIFICATION.md) owns proof and procedures, [Status](STATUS.md) owns current delivery/gaps, and [Architecture follow-up](ARCHITECTURE_FOLLOW_UP.md) owns the bounded ordered proposals from this audit. The external Get to Appstore checklist is manually reconciled, not synchronized by these files.

Before a change, follow the affected producer → durable representation → consumer → acknowledgment/retry path, including owner/consent/lifecycle transitions and external readers. Use existing evidence first; select tests for changed contracts rather than rerunning every prior phone script. A filename or a passing test alone does not establish an active route or production readiness.

## Current flow

`MirrorJournalApp` opens the existing SwiftData schema → `MirrorJournalApp` owns `JournalAppRuntime`, which composes persistence/cloud/voice dependencies; `AppRootView` presents them → Let’s Talk starts `LiveVoiceSession` → caption pieces persist locally and assemble the speaker-labelled schema-4 script → End finalizes the session package → End joins an already-running same-owner checkpoint pass before rechecking the exact cloud acknowledgment, which permits one `FullTranscriptOrganizer` request → `VoiceOrganizationRecovery.applyFull` saves organized fields and one session receipt → a same-owner durable-organization callback requests Supabase backup of the journal and receipt independently of tab navigation, including valid empty results. Conditional audio fallback and retries preserve their existing durable local evidence. Google Sheets runtime integration is retired.

On activation, pending real sessions recover before eligible completed-day reflection. Initial live context includes the up to 8,000 UTF-8 bytes of today's notes. Requested historical days use the separate authenticated Supabase reader described below. Runtime conversation and post-End extraction use distinct instructions.

Journal “+” separately saves exact text and an embedded `TypedJournalOrganization` job in `DailyEntry`, then uses the same organizer while voice is idle. `JournalAppRuntime` resumes eligible jobs on startup/foreground maintenance. Local field-generation markers protect intervening manual edits; no new cloud table or voice session is created. [Typed recovery contract](ORGANIZATION_RECOVERY.md#typed-additions).

PersonalProfileStore owns a same-container committed-save observer that only invalidates RAM history caches. Preparation retains a normalized sentence corpus across per-Talk random samples, guards owner/date/calendar/decision changes and checks archive revision before fetching. AppRootView no longer rebuilds history inside every save notification. [Evidence and cold-device limit](HANG_INVESTIGATION.md#build-29-voice-history-preparation-hang).

The [native GPT-Live WebRTC path](GPT_LIVE_WEBRTC_PROTOTYPE.md) can use a Debug override or a configured pair of HTTPS functions on the same Supabase project. The setup function creates the OpenAI session and the phone exchanges audio directly with OpenAI. The organizer reads the acknowledged transcript revision by session ID and returns structured fields. The existing coordinator, checkpoint and local contribution receipt own journal finalization. Legacy AI requests still use the existing gateway configuration.

Live audio hardware is owned by `LiveVoiceAudio` on one process-wide serial executor, including activation/recovery and teardown; `LiveVoiceSession` stays on MainActor and reads only lightweight snapshots. End immediately disables new capture, then drains accepted input while final server audio remains eligible. Full shutdown closes the capture file before acknowledging coordinator finalization, and stale callbacks cannot affect a replacement session. [Physical hang evidence and verification limits](HANG_INVESTIGATION.md#build-30-bluetooth-transition-and-end-hardware-waits).

Conversational interruption only coalesces output queue clearing through `VoiceInterruptionPolicy`; it does not append stop/listen instructions or start/cancel a lookup. GPT-Live owns ordinary conversation and semantic delegation. `VoiceRecallCoordinator` begins new historical work only after a provider client-delegation event; caption wording alone cannot trigger it. Captions update a bounded current-request window, and later delegations use fresh unclaimed speech with prior intent retained for year/field follow-ups. Pending early delegations, stop-only cancellation, session/owner validity, deadlines and request-bound append tracking remain. Related captions can revise already-delegated work after the scheduling debounce. New speech after delivery returns control to the model; it is not classified into a topic by application keyword rules. Final recall updates use commentary with verified data rather than session-wide read/listen directives. Local playback clearing still relies on delayed captions and does not establish acoustic barge-in accuracy or server-generation cancellation. [Contract](DAY_MEMORY.md#integrated-request-coordination), [proof](VERIFICATION.md#delegation-owned-conversation-repair).


## Offline voice notes

The Let’s Talk microphone selects **Record on this phone** until the network is available and the current owner has allowed AI sharing. Online users can explicitly enable AI conversations or choose a local recording. The runtime owns the queue through the voice coordinator so offline capture and Live cannot share the microphone. A local SwiftData job pins owner, session UUID and civil day before the protected CAF writer starts. End closes the audio file. During foreground use, the recovery task checks connectivity and account authority and transcribes the file on-device. It atomically appends the words to the latest journal text and marks the job applied. Ordinary authorized journal backup covers the resulting entry. Offline audio and queue records stay on the phone and currently have no automated expiry. Retries pause after three transcription failures. Local notes do not start a GPT conversation or create a fabricated two-speaker transcript.

## Backend HWMT schedule

`supabase/functions/hwmt-runner` is a secret-authenticated worker; the deployed scheduled-backend migration owns settings, leases and source FKs. `AIUsageSettingsView` saves owner clock/zone/threshold via `SupabaseBackup`, which receives canonical findings and excludes managed-day findings uploads. `HWMTAnalysis` gates local inference after managed handover. The baseline deployment was recorded earlier; current operator activation and the newer server-consent rollout require separate evidence. Do not use historical build-18 installation as current device status. [Actual status and design](HWMT_BACKEND.md).

## Session storage integration

`ConversationTurnCapture.swift` keeps local pieces/proofs and the serial acknowledged outbox. `SessionTranscript` is the active schema-4 cloud package: plain speaker-labelled text, with session metadata outside it. `SupabaseBackup` dispatches `checkpoint_session_conversation`; active snapshots skip historical raw construction (the hang repair). Organization receipts use `session_contributions` after exact closed-source acknowledgment and link to the organized journal day. `DailyConversationBridge` adapts retained session scripts into existing local readers/models; matching phone restore preserves original local evidence.

The active post-retirement client uses current journal/findings/session/receipt cloud paths; retained legacy snapshot readers are not new cloud writers. An authenticated private tombstone RPC identifies owner-approved retired test sessions; sync does not resurrect them. Historical local decoders and full lossless snapshot capture still serve existing phone stores/private restore. Production retirement and build-15 installation are verified; [scope and gates](LEGACY_SESSION_RETIREMENT.md).

The integrated source rejects logical receipt aliases before using evidence. Blank compact restores without a final receipt carry `restoredNeedsReview`; organization, direct apply and coordinator recovery preserve that hold. A missing receipt cannot distinguish never-applied speech from partial work already present in the journal. Same-phone restore retains original metadata and checkpoints; completed receipts remain authoritative. This is an explicit review boundary, not cloud backup of the local recovery ledgers. The profile decision subset now has separate owner/revision-checked backup; scan and timing caches remain local. [Current scope and production constraint gate](LATEST_BUILD_REVIEW.md).

## Active ownership

| Area | Files |
| --- | --- |
| Store opening/error retry, isolated UI fixtures, background task | `MirrorJournal/MirrorJournalApp.swift` |
| Tabs and UI lifecycle forwarding | `MirrorJournal/AppRootView.swift` |
| Service composition, archive startup, activation recovery/reflection, background maintenance and notification removal | `MirrorJournal/Services/JournalAppRuntime.swift`, `WorkflowExecution.swift` |
| Round voice action, state/errors, settings navigation | `MirrorJournal/Features/Journal/LiveVoiceView.swift`, `JournalRecordButton.swift`; `Features/AI/ConnectionSettingsView.swift` |
| Live WebSocket, deadlines, silence policy; serial audio graph/capture/playback | `MirrorJournal/Services/LiveVoiceSession.swift`, `LiveVoiceAudio.swift`, `ConversationGuideController.swift`, `VoiceRecallCoordinator.swift`, `VoiceLookupDelivery.swift` |
| Spoken style/guide | `MirrorJournal/Resources/ConversationGuide.txt` (bundled; missing file fails visibly) |
| Capture persistence, close/process/recovery, daily reflection | `MirrorJournal/Services/VoiceJournalCoordinator.swift`; failure-only local caption retry journal in `LegacyCaptionRecovery.swift` |
| Section recovery, private diagnostics/checkpoints, chronological partial/final application | `MirrorJournal/Services/VoiceOrganizationRecovery.swift`; [contract](ORGANIZATION_RECOVERY.md) |
| Full-script package and direct-field organization | `MirrorJournal/Services/SessionTranscript.swift`, `FullTranscriptOrganizer.swift`; old sentence/projection helpers remain for historical readers |
| Sessions, fragments, receipts, atomic append/scalar update, schema | `MirrorJournal/Models/VoiceConversation.swift` |
| Diary, calendar, manual editing, past table | `MirrorJournal/Features/Journal/JournalView.swift`, `CalendarMonthView.swift` |
| Dates, ratings, numeric/time input | `MirrorJournal/Utilities/DateKeys.swift`, `DateEditPolicy.swift`, `RatingScale.swift`, `EntryValueFormatter.swift` |
| Local entries/findings/save retry | `MirrorJournal/Models/DailyEntry.swift`, `AIFinding.swift`; `Services/JournalPersistence.swift` |
| Reflection request and eligibility | `MirrorJournal/Services/OpenAIClient.swift`; `Utilities/AnalysisPolicy.swift`; `VoiceReflectionPolicy` in coordinator |
| Keychain/configuration screens | `MirrorJournal/Services/KeychainStore.swift`; `Features/AI/APIKeySheet.swift` (a pushed view despite its name) |
| Lock Screen lifecycle/widget/End action | `MirrorJournal/Services/JournalVoiceActivity.swift`; `JournalActivityShared/JournalVoiceAttributes.swift`; `MirrorJournalLiveActivity/JournalVoiceWidget.swift`; `Config/*.plist` |
| Archive import and content-free diagnostics | `MirrorJournal/Services/JournalArchiveImporter.swift`, `DebugHealthReport.swift`; `scripts/verify_archive.py` |
| Reviewed historical DOCX import | `scripts/extract_journal_documents.py` preserves dated cells plus a private pending/source manifest; `MirrorJournal/Services/HistoricalJournalImporter.swift` validates full expected/desired snapshots in an isolated context. Debug-only startup reads `Library/Caches/JournalDocumentImport.json`, saves atomically, writes a content-free import report, then deletes the transfer. No new model or package. |

## Data and boundaries

- `DailyEntry`: unique day key, nine text fields + optional rating, import metadata, update revision and sync state. `AIFinding`: separate reflection payload and source timestamp.
- `VoiceConversation`: pinned day, local UUID/remote ID, close/applied state, duration, audio filename, optional recovered words. `isJournalSession` defaults false for migration; new normal talks explicitly set true. Recovery/reflection exclude old unmarked development talks.
- `VoiceTranscriptFragment`: unique session/event key, speaker, exact received text, sequence and optional audio timestamps. `VoiceJournalContribution`: one immutable receipt per session, extracted sections/evidence and user words. `DailyJournalProjection` in the existing receipt JSON recomposes reflective additions by session start/UUID, keeps the latest chronological scalar, and checkpoints manual edits/clears without changing the SwiftData schema. The receipt, daily update and applied marker save together. This is session-level receipt with optional per-section quote/fragment-ID provenance in its JSON. Recovered audio is explicitly labelled; no fabricated fragment references or complete heard/unheard playback history. Older receipt JSON decodes without a schema change.
- Raw microphone CAFs live under private Application Support/LiveVoiceAudio. SwiftData stores transcripts; Keychain stores API/sync secrets. Approved real-journal text backup is now implemented through Supabase, gated by owner sign-in and first-upload approval; no cloud audio. Eligible new recordings follow the interrupted-call two-day fallback below; transcripts have no automatic expiry.
- Live: URLSession WebSocket (direct in unconfigured Debug, gateway-routed when configured) `/v1/live/sessions`, `gpt-live-1`, masculine `meridian`, `store:false`, 24 kHz mono PCM16. Standard input path by default: a physical probe found VoiceProcessingIO produced zero frames. Muted capture mixer keeps input active; ordered playback has 200 ms warmup/250 ms short-output release. Do not blindly re-enable voice processing.
- A microphone watchdog, bounded queues, session-generation guards and close deadline expose failures. Ordinary route changes use bounded audio recovery; genuine interruptions resume only with iOS permission and otherwise end through the existing failure path. No silent new Live session is started. Active listening survives lock/background; connecting is canceled on background. Silence policy sends one nudge after five quiet seconds, rearmed by user transcript; a periodic guide controller tracks speaker activity, ignores duplicate/stale fragments and may send `session.instructions.append` after 210 seconds during a quiet gap. It is not semantic topic classification; model compliance still needs conversation acceptance. End binds finalization to its captured session and blocks a new Start until complete.
- Organization: `SessionTranscript` freezes schema-4 text; `FullTranscriptOrganizer` sends one gpt-6-luna request, structure-only direct fields, store:false and 300-second timeout. `AudioRecoveryLedger` persists result before `VoiceOrganizationRecovery.applyFull` atomically applies one receipt. No chunk transport, sentence-ID validation or shortened dialogue context. [Contract](ORGANIZATION_RECOVERY.md).
- Reflection: Responses using `HWMTRequest.model` (`gpt-6-luna`), current entry + up to seven earlier nonempty entries, `store:false`. One eligible completed day per activation pass, not a guaranteed midnight or weekly job. Stale completed-day findings have an explicit refresh inside the existing disclosure; compare source revision again after the request before updating the one finding. Failure preserves the prior result.
- App minimum iOS 17; on-device saved-audio recovery uses iOS 26 SpeechAnalyzer assets. No Apple Intelligence requirement. Supabase uses the pinned official Swift package; audio remains native. Project Swift language setting is 5.0; installed compiler version is a separate environment fact.

## Supabase

`SupabaseBackup.swift` presents and serializes cloud operations; `SupabaseAccountSession` owns SDK identity and generation, `CloudJournalReader` owns read-only retrieval, `CloudCheckpointSync` owns checkpoint transport, and `CloudSnapshotStore` owns snapshot/restore operations. `SupabaseSnapshots.swift` retains the existing compatibility codecs; `SupabaseSettingsView.swift` is a pushed settings route. Cloud records use owner-scoped tables with JSONB payloads, stable keys, composite parent constraints and invoker CAS RPC; compact sessions and their new direct receipts extend the original six-table contract. Local SwiftData schema is retained; the obsolete Sheets queue is removed. See [schema, configuration and privacy](SUPABASE.md). New reflection requests/UI use only Health, Wealth, Mood and Time; legacy extra model properties remain for lossless local compatibility.

## Single-day live memory

`MemoryDateResolver.swift` resolves explicit/local-relative dates; `DayMemory.swift` owns compatible legacy/compact-session and receipt retrieval, source attribution and one-day per-call cache; `DayMemoryAnswerer.swift` selects and validates exact quotes using the existing mini model. `LiveVoiceSession` handles client delegation asynchronously and sends bounded thinking/commentary context. `SupabaseBackup.readDayMemory` uses the existing authenticated SDK client and RLS with SELECT only. `VoiceJournalCoordinator` wires it without a UI change and passes the pinned date to extraction. [Flow, privacy and limits](DAY_MEMORY.md).

## Retained legacy paths

Unused dictation, whole-day record/review and manual-analysis screens and their exclusive clients are removed by the approved unification. `EntryField`, `JournalRecordingDraft` and stored legacy model fields remain where current editing or recovery uses them. Audio conversion and transcript-segment helpers are shared services. `HistoricalEntrySheet` remains a historical reader; current `JournalView` reads dates inline. Compatibility decoders retain saved data. [History](history/README.md) preserves prior behavior/acceptance; [unification scope](CODEBASE_UNIFICATION.md) explains the intentional source retirement.

Conversation steering uses the documented [Live instructions append event](https://developers.openai.com/api/docs/guides/live-delegation#send-the-right-kind-of-update); append acceptance is not proof of spoken behavior.

Explicit full-section reading: `Services/DayMemoryReadout.swift` resolves reading intent/section focus and hands complete original cached field text to the existing Live session. `SingleDayMemory` skips quote selection for that request; current delegated delivery uses verified commentary as described above; older instruction-based delivery records are historical, not an additional steering channel. All speech remains GPT. Normal memory answers retain the existing quote-selection path. No storage/schema or audio-capture changes.

Historical daily-cloud dialogue (superseded by session source storage): `daily_conversations` derived one owner/date record with sessions and complete user/GPT turns from the existing capture ledger. That earlier upload RPC refreshed touched days within its transaction; this is not the active schema-4 checkpoint writer. [Backend contract](SUPABASE.md#historical-daily-conversation-records) owns ordering, completeness and retry details. Retained readers decode this old representation where available; current retrieval uses the active session/journal contract.

Current turn capture path: `Services/ConversationTurnCapture.swift` owns provisional speaker-run assembly, atomic local checkpoints/outbox, receipt/status and crash reopening. Coordinator forwards new-session captions/playback and attempts 30-second/End checkpoints; Supabase owns authenticated RPC transport. Existing settings render staged per-turn status/retry. Current uploads use the deployed compact session RPC and separate final session receipts. V2 daily checkpoint support remains only for retained historical evidence and explicit reconciliation; it is not the current upload destination. [Contract and activation limits](TURN_CAPTURE_STAGE.md).

## Interrupted-call audio recovery

The existing on-device transcriber is conditional fallback. `AudioRecoveryLedger` persists operation IDs, exact append text, frozen full package, provider result and organized-result confirmation. The coordinator reuses saved candidates and appends once without matching or review gates for new sessions. Cancellation and disk errors do not consume the initial attempt plus two transcription retries. Cleanup has a two-day execution cadence and removes only managed eligible audio after joint journal/receipt confirmation or exhausted transcription failures; text remains. Historical source-choice data is retained for compatibility. [Contract](INTERRUPTION_RECOVERY.md).

Retained local/legacy caption read/restore bridge: `DailyConversationSource.swift` validates exact v2 proofs and `DailyConversationBridge.swift` rejects contradictory legacy inputs. Legacy snapshot decoders can read daily dialogue representations; these are not the current production cloud table inventory. Missing-only restore checks every existing local identity, including non-uploadable development records. Conversation/receipt metadata remains separate and mutable; legacy fragment decoders/local evidence remain for compatibility; the retired production cloud fragment tables are not an active retained source. New captures use compact session storage; physical Talk/restore acceptance remains separate. [Stage scope](CHECKPOINT_SAFETY_STAGE.md).

Staged caption projection recovery: `VoiceConversationStore.materialize` atomically inserts missing immutable `TurnPiece` sources with original IDs/sequences/timestamps and the matching counter. Coordinator invokes it before later captions, End, recovery and organization. Existing differences/organized-source gaps are held with a persistent per-session retry/review warning. A rolled-back empty context is not retried as if it still contained the missing insert. Non-staged capture retains its existing direct insert path.

Civil-day identity: DailyEntry retains its explicit dayKey and original absolute date on restore. VoiceConversation adds nullable local-only journalDayKey (excluded from wire payload); new capture pins the original day, restore pins the checked envelope, and legacy resolution uses only trusted receipts or unique exact-date journal evidence. Unknowns remain local holds. Organization/eligibility and UI date anchors use the key rather than converting source midnight through the current zone. The upload worklist discovers newly closed sessions while an older request awaits; failed IDs are bounded per pass. [Scope and migration proof](CHECKPOINT_SAFETY_STAGE.md).

## Saving integration and explicit source review

SupabaseBackup supports an explicit injected SDK client for isolated integration; its ordinary initializer retains the production HTTPS/publishable-key/Keychain checks. The original-date review reads only held conversation/receipt records, binds evidence to the signed-in scope and rechecks fingerprints before applying. SupabaseSnapshots saves pins atomically in an isolated context, then mirrors only confirmed fields into cached main-context models without saving/rolling back unrelated editor changes. General restore remains all-or-nothing and conflict-strict.

The local reconciliation migration adds a separate owner-invoker recovery RPC with both session and legacy revisions, complete stored-source validation and immutable prior proof bytes/metadata. Normal closed checkpoints stay immutable. The guarded native harness constructs reviewed synthetic candidates and exports before/after fixtures for SDK/SwiftData tests. This is engineering recovery, not automatic app reconciliation or historical conversion; stale closed outboxes are not silently reset. [Evidence and limits](VERIFICATION.md#sdk-source-reconciliation-and-narrow-day-recovery-november-5).

## Staged phone recovery after server reconciliation

ConversationTurnCapture retains optional append-only server copies, a reviewed effective pointer and a separate projection state inside its existing JSON archive. Original source/retry/acknowledgment fields remain unchanged. SupabaseBackup probes all closed records through owner-scoped revision heads and cached bodies, including already-acknowledged records; explicit acceptance forces a fresh body and fingerprint check. DailyConversationSource exposes the shared strict proof validator. Settings previews verified additional captions; VoiceJournalCoordinator projects missing raw pieces only when existing organization/recovered-source choices remain safe. Known unresolved server evidence or a corrupt archive blocks source processing. [Flow, tests and remaining gates](SERVER_CHECKPOINT_RECOVERY.md).

Retained startup-context helper (superseded for the active initial-input route described below): `RecentJournalContext.swift` selects bounded dated excerpts from the previous seven civil days of local committed DailyEntry notes and owns generation/scope-guarded optional delivery. Coordinator supplies a seven-record bounded read; Live starts it after the first microphone packet and sends silent thinking appends. It has no model, cloud read, profile/cache write or schema. Exact-date cloud recall remains separate. [Selection, cost and lifecycle limits](DAY_MEMORY.md#recent-context-at-talk-startup).

Topic recall: `TopicMemory.swift` parses explicit topic requests, builds a literal-keyword metadata query, keeps one bounded scoped result and validates small dated source excerpts with the existing DayMemoryAnswerer. SingleDayMemory routes undated topic requests separately; SupabaseBackup checks current owner/session and supplies metadata/journal-only DayMemoryReader reads. AppRootView/VoiceJournalCoordinator wire the existing Live delegation path. No schema/index/profile/model addition; full exact-date retrieval is retained. [Bounds and limits](DAY_MEMORY.md#bounded-topic-recall-during-talk).

Local AI usage: `AIUsageLedger.swift` owns an atomic content-free per-attempt archive, reported counter validation, receipt deduplication and crash markers. `AIUsageTransport` wraps the existing organization/reflection/evidence/legacy text request boundaries; Live registers its attempt durably, then forwards cumulative seconds/End to the bounded `VoiceUsageRecorder.swift` worker without awaiting metering writes in the receive loop. Compatible partial receipt fields merge only in computed totals; original records remain unchanged. `AIUsageSettingsView.swift` is a pushed Settings summary. No source content, profile, cloud/schema or request-policy change. [Counter/durability/pricing limits](AI_USAGE.md).

## Reviewed profile foundation

`ProfileEvidence.swift` reads committed user fields and validates completed contribution receipts in an isolated context. `ProfileScanCursor.swift` persists field/UTF-8 positions and bounded sentence carry for exact saved-day fingerprints; only complete three-field scans earn full-day completion markers, and changed sources restart safely. `PersonalProfileStore.swift` retains held cursors and a persisted rotating seven-date probe position, so missing/ineligible backlog does not fill a fixed queue or expand source reads beyond the existing bound. It incrementally persists source-linked suggestions, user acceptance/corrections, dismissal tombstones, source-review state and owner binding in protected atomic local JSON; no SwiftData migration or cloud profile table. `PersonalProfileSettingsView.swift` provides explicit review and optional GPT sharing, default off. JournalAppRuntime owns the store; idle foreground maintenance advances one prior day, and VoiceJournalCoordinator joins bounded accepted context to existing optional startup delivery. [Contract, limitations and safety boundaries](PERSONAL_PROFILE.md).

Privacy/backup hardening: `ProtectedAudioFile.swift` requests explicit new-file protection and refuses occupied/symlink audio paths before capture; both live and retained native recorders reuse it. `AudioRecoveryLedger.swift` commits copied state before memory changes and rejects unexpected cleanup file types. SupabaseBackup binds restore previews to owner/generation and revalidates SDK ownership around sensitive operations/receipts. Existing Keychain, RLS, data schema and voice provider remain. [Actual coverage, retention and limits](PRIVACY_BACKUP.md).

Retained historical recovery source-choice compatibility: VoiceJournalCoordinator writes a ledger intent before SQL projection, uses the existing conversation failure field as a durable hold, confirms/clears the two stores in ordered phases, and checks resolved history against current selection. Organization/expiry stay held on incomplete or mismatched decisions; raw SQL projection and ledger are not atomically backed up. [Protocol](INTERRUPTION_RECOVERY.md).

Historical evidence selection omits the raw recovered projection and validates completed contribution receipts against session/day identity and source quotes. Held candidate receipts are excluded; original captions and distinguishable prior saved contributions remain separate sources. Topic excerpts accept only supported dated journal fields. See [Day memory](DAY_MEMORY.md#recovery-evidence-boundary).

`VoiceOpening` produces a bounded opening policy from the start-time local clock, today's note availability and one prior completed real-session existence query (or at most seven newest committed local journal rows). It sends no historical note text in the opening policy, makes no first-ever-use claim and chooses one of four invitation angles for model wording. The same policy is used at session configuration and first-microphone greeting; one-greeting/yield instructions prevent intentional restart from late context. `VoiceLookupDelivery` owns a 15-second deadline and per-request freshness guards independently of microphone capture, replacing the unbounded live-memory Task. See [live delegation](DAY_MEMORY.md#bounded-live-delegation).

Legacy caption failure recovery is separate from the disabled v2 cloud outbox. `CaptionRetry/pending.json` holds immutable failed pieces plus pinned session/day metadata and any conflicting versions. Normal successful captures still use `VoiceConversationStore.receive`; after failure, new pieces are journaled before the existing `materialize` helper retries the full raw projection. Identical saved-prefix transport replays keep the saved identity/receipt/order without allocating another pending slot; changed source under that ID stays held. A prefix-read failure persists optional provisional-order provenance, including for dependent later pieces. Once the prefix is readable, exact saved IDs use its canonical order and only flagged provisional positions may close duplicate slots; unmarked gaps and genuine source conflicts stay held. Original queue evidence remains until independent acknowledgment. A separate ModelContext verifies exact persisted fragments/counter before matching pending entries are retired. The existing `reconcileStagedCaptions` entry point now also replays legacy work, preserving its End/recovery/organization callers. The existing foreground recovery trigger includes caption work. No SwiftData schema or backup wire format changes; pending JSON is local-only.

## Automatic past-report startup context — local stage

`PersonalProfileStore.startupContext` now owns app startup history via `VoiceJournalCoordinator.configure(startupContext:)` in `AppRootView`. It freshly reuses `ProfileEvidenceReader` and `ProfileScanCursor`, selects up to five exact dated sentences after seven eligible days within 28, and combines separately enabled accepted profile items. The old coordinator recent-note selector remains for legacy/tests but is bypassed by the app's supplied provider. Atomic owner-bound profile JSON stores new optional enable/override fields without a SwiftData migration. Settings exposes automatic correction/dismissal/disable. [Selection, bounds and limits](PERSONAL_PROFILE.md).

## Session activation and upload pause

New Talk enables durable capture before starting the microphone; saved upload pause and owner approval remain. Settings describes capture rather than exposing a disable switch. Immutable older pending requests retain their wire format until acknowledgment; finalized schema-4 packages use the approved recovery offset and matching session/revision receipt. [Contract](TURN_CAPTURE_STAGE.md).

## Contextual HWMT batching

`HWMTBatching.swift` selects complete ended dialogue, counts only new primary user words, validates source references/quotes and builds capacity-linked continuations. `HWMTAnalysis.swift` persists pending jobs, enrollment and completed receipts atomically with `AIFinding` in an isolated context; `HWMTRequest.swift` uses the existing metered gpt-5-mini Responses path. `VoiceJournalCoordinator.hwmtSources` reuses the outbox/recovery gates and clearly separates confirmed recovery alternatives. Settings/Journal show status, minimum, retry and reviewed replacement. `FindingBackup` omits local prompt jobs but retains completed source metadata in the existing day row. Compact restore keeps a local raw-document annotation for original turn IDs/revision. `NightlyBackup`/the existing app-refresh handler request best-effort day-end work; foreground and End handle catch-up. [Contract and current staging](HWMT_BATCHING.md).

## Personal timing evidence

`PersonalTiming.swift` parses strict civil-clock reports, preserves source/date/temporal distinctions and derives circular descriptive statistics. `TimingEvidenceReader.swift` checks committed lightweight headers and bounded selected-day evidence, allowing qualified imports. `PersonalProfileStore.swift` incrementally caches revisions in its owner-bound local archive and appends at most 3,000 bytes through existing optional startup delivery; Settings shows coverage/examples. No scheduler, model/API request, backend schema or voice change. [Contract](PERSONAL_TIMING.md).

## App technical diagnostics

`AppDiagnostics.swift` supplies fixed-schema owner-partitioned protected rolling logs with a bounded producer buffer and serial utility writer. Voice state/coordinator, outbox receipt callback, HWMT and Supabase backup record only technical metadata. `AppDiagnosticsSettingsView.swift` exposes current-owner controls/export; `scripts/read_app_diagnostics.py` validates private Mac copies before display. No remote transport or database change is present. [Coverage, privacy, retention and operator instructions](DIAGNOSTICS.md).

## Active backup capture and responsiveness

`SupabaseSnapshots.CaptureSelection` defaults to full lossless capture for restore/conflicts. `SupabaseBackup.captureAvailable` requests only journal/finding/contribution snapshots, and receipt bootstrap requests contributions only. Both preserve day/receipt holds and pin persistence while avoiding legacy raw payload construction and fragment fetching/sorting. Compact raw upload is unchanged. [Physical hang diagnosis, synthetic measurements and rollout limit](HANG_INVESTIGATION.md).

## Shared reading and durable profile decisions

`JournalReadResult.swift` defines a versioned date/session response using the same `SupabaseBackup.readJournalMemory` and `DayMemoryReader` as Talk. [Limits, attribution and native caller contract](JOURNAL_READING.md). `PersonalProfileStore.DecisionBackup` projects only durable choices; `SupabaseBackup` isolates profile writes from journal batches and offers conflict-strict profile restoration independently of unrelated journal conflicts. General restore validates choices first, then saves SwiftData and the atomic profile file; a failed file write leaves acknowledgement pending for safe retry. [Schema, cache boundary and cross-store limits](PROFILE_BACKUP.md).

## Home-screen manual rating

 `DayRatingControl.swift` uses DailyEntry and JournalPersistence, then requests the existing Supabase snapshot writer. A scoped persisted manual-selection marker distinguishes tap feedback from spoken ratings. Supabase exposes receipt matching for the current journal snapshot and queues another sync when a tap arrives during upload. Missing/null rating keys compare equivalently for legacy receipts/bootstrap/restore; newly serialized journal payloads include the key. No table migration or OpenAI call.

## Brief action feedback

`AppFeedback` owns replaceable transient notices, rendered by `FeedbackToast` at the root and relevant modal surfaces. Only explicit saves and blocked time edits produce notices; background sync and navigation remain quiet. Time saves retain one correction after a blank first entry. `ManualTimeEditRepair` is a DEBUG-only operator import with owner, date, expected marker and value-hash guards; it does not infer repair eligibility from a present-day value.

## Adaptive Talk sampling
PersonalProfileStore owns a RAM-only owner/day sample, prepared on foreground/configure and idle refresh. Talk consumes it and queues a new random sample. TalkHistorySample selects Journal/For tomorrow independently of profile receipt eligibility. Inactive unorganized user captions form a bounded separate block; recovery projections are never read. RecentJournalContextDelivery retains generation/scope cancellation and conservative 256-byte transport. Profile/timing validation and requested cloud memory remain separate. ConversationGuideController now gives a brief 210-second opportunity cue between exchanges instead of a three-exchange paragraph.

## Initial memory and fast journal recall
JournalVoicePrompt now carries historical reference text in session.input; preparation completes before socket/audio startup. It no longer trickles the same startup data after the microphone starts. Input opening is bounded to 1,500 UTF-8 bytes and historical lines to 6,400 bytes plus a fixed wrapper, conservatively below the documented 8,192 combined input tokens. Today's data stays separately labelled with instructions (8,000-byte data bound; current guide plus data remains below 16,384 tokens). Reference data is not new user speech.

PersonalProfileStore builds an extractive month-spanning archive overview (up to 10,000 local historical dates; three spaced dates per month; Journal/For tomorrow). RAM cache is owner/revision/decision scoped. It is not an AI-synthesized identity or semantic search. Recent seven-day sampling still prepares, but whole-line input budgeting may omit excerpts. Supplied records retain dates and plan labels. SwiftData's existing unique dayKey provides exact-date indexed lookup across the saved archive; committed context is re-read for each newly selected local date. SingleDayMemory optionally uses that journal snapshot, returning attributed original sources directly without a quote-selector call. Conversation/findings requests upgrade a local selection to the existing authenticated all-source cloud reader; explicit refresh uses cloud. Missing local dates fall back to cloud, never claim global absence. Selected-day follow-ups retain existing per-call caching/refresh semantics.

Lookup acknowledgment is a commentary append tied to the delegation, replacing empty thinking acknowledgment suppression. The existing whole-operation deadline/cancellation remains. Diagnostics distinguish read duration, total loaded/sent result time, append acceptance, failure categories and timeout. Playback keeps AVAudioPlayerNode running across empty queue boundaries rather than pausing/restarting every gap; initial jitter warmup remains. Queue-empty observations are not proof of audible underrun. Context preparation is suppressed on foreground reentry during active Talk and no next-sample scan is queued while audio is active.

## Recoverable Live audio routes
LiveVoiceAudio observes session route changes, engine configuration changes and media-service resets. Notifications schedule serialized MainActor recovery outside the engine notification callback. A stable route/format signature suppresses redundant self-generated configuration notifications. Recovery detaches the old tap without finishing the microphone AsyncStream, invalidates playback callbacks, stops old nodes and retries activation/new engine construction after 100/200/400/800/1600 ms. Each attempt reads the current iOS input rate/channels, constructs fresh nodes and reinstalls capture while retaining the WebSocket/session and existing file writer. No receiver-to-speaker override is reapplied.

VoiceAudioCapture converts each observed input format to 24 kHz mono PCM; a new converter is created when the buffer format changes. New protected CAFs use stable 24 kHz mono float processing, populated from the converted PCM, so Bluetooth rate/channel changes cannot append incompatible native buffers. Existing recordings are untouched. Capture conversion/writes are serialized. Playback has generation guards: old stop/flush completions cannot advance heard frames. Pre-switch scheduled audio is conservatively discarded/marked interrupted, with up to 250 newly arriving packets held during recovery. This is not gapless playback or proof every syllable was heard. End cancels recovery and removes observers before finishing capture, preventing microphone restart.

A genuine interruption suspends audio and drops incoming speech rather than growing an unbounded queue. Resume requires iOS shouldResume; an interruption lasting ten seconds, denied resume, exhausted retries or queue overflow ends the session through the existing failure/recovery path. Source capture, receipt, retention and organization contracts remain.

## Source-review toast
LiveVoiceView observes VoiceJournalCoordinator.sourceReviewNoticeKey instead of rendering the permanent source-review text/link. The key includes affected session IDs and phone/cloud revisions; it does not clear any hold. AppFeedback hashes it into a bounded 32-entry UserDefaults acknowledgment list and uses the existing six-second informational toast. Same-key syncs/relaunch remain quiet; a changed held revision can notify again. Existing Supabase review controls and persistent local-storage errors remain.

## Personal web overview

`admin/` is a standalone static owner-authenticated read-only dashboard. It reuses current cloud tables without app/schema changes; metadata-only polling and tab-scoped Auth are independent of native capture. [Access, projections, tests and deployment](PERSONAL_DASHBOARD.md).

## Server credential foundation (integrated source; hosted activation pending)

`server/live-gateway` is a separate Node Live/Responses gateway with pinned dependencies and isolated tests. It verifies the existing owner through user Auth/RPC before fixed provider requests using a server-held key. `AIRequestGateway` obtains a verified SDK JWT through `SupabaseBackup.aiGatewayToken`; shared `AIUsageTransport` routes text operations to the Supabase `journal-ai` function and preserves accounting. Talk organization uses one shared session organizer and one `organize-talk` server handler; the retained Node full-audio relay shares the same account/consent validation. Scope checks gate dispatch/result delivery. All builds fail closed without authenticated server access; the personal Debug key route and key-entry screen are removed. Tracked gateway configuration is empty; hosted activation remains unverified/pending in the recorded evidence. Native integration is in main and must not be described as absent from the combined app. Journal/receipt storage, prompts/models, audio/voice, HWMT worker and separate account work remain intact. [Limits and gates](OPENAI_CREDENTIAL_CHECKPOINT.md), [server contract](../server/live-gateway/README.md).

### Optional gateway authorization/control stage

`renewal.mjs` consumes nonce-bound fresh app JWT control frames outside the provider stream. `control-store.mjs` sends bounded RPCs to `control-worker.mjs`, which serializes a separate protected local SQLite control database across workers/processes. Same-owner leases, operator block/epoch and fixed-window attempt/reserved-time checks precede provider admission and renewal. This is not a journal/phone database or an actual billing ledger. `LiveAuthorizationRenewal` now intercepts gateway controls before provider events and binds asynchronous fresh-token replies to account/call/socket identity; it stays active through End drain and stops on final cleanup. `startup.mjs` validates the protected store and explicit policy before a loopback listen. The server gateway remains unconfigured in tracked settings; hosted and physical acceptance are open. [Exact boundaries and dependencies](../server/live-gateway/README.md#renewable-authorization-and-shared-controls--isolated-stage).

### Session-lifecycle authority candidate

The gateway Auth adapter now requires a structured own-login RPC grant and caps Live/HTTP authority at its expiry; renewals cannot transfer a call to a different login. Revalidation before dispatch/delivery and revision-bound polling handle revocation/stale-check races. The SQL functions passed isolated PostgreSQL/Auth/PostgREST verification and are present on hosted Supabase. General journal RLS is unchanged. Native sign-out invalidates local owner scope before remote SDK logout and retains pending data; stale callbacks/status cannot replace newer authority. [Exact schema/approval dependency](SUPABASE.md#gateway-auth-session-check), [verification limits](VERIFICATION.md#account-revocation-and-session-lifecycle--isolated-candidate).
## Explicit AI sharing (native integrated; server rollout separate)

`AISharingConsent` owns versioned local permission and withdrawal markers. `AppRootView` supplies its UI environment; Supabase account/login lifecycle binds it directly. `AISharingConsentView` opens from Enable AI conversations or Settings. `AIUsageTransport`, primary Live send/socket paths and dormant transcription WebSocket enforce leases; denied/stale requests preserve source work and known numeric usage. Server HWMT permission uses separate schedule metadata/grant-stamped jobs and exact-grant checks in worker/SQL. Native pipeline, journal storage and credential work remain separate. [Full flow/relationships/rollout](AI_SHARING_CONSENT.md).

## Release resource boundary

The app's filesystem-synchronized group previously treated the ignored owner archive as an implicit resource. Project Release settings now exclude raw data/document/recording formats across app-owned targets; the app explicitly retains ConversationGuide.txt. A post-build release wrapper checks approved resource inventory, required app/extension binaries, guide bytes and the pinned dependency privacy bundle. The wrapper runs after metadata/signing; final exported artifacts must also pass the standalone checker. Plain Xcode success alone is not distribution clearance. Release's bundled-import guard returns nil before resource lookup or store access; Authenticated import and the pure import/restore logic remain unchanged. [Contract and reproducible commands](RELEASE_RESOURCE_PRIVACY.md).

## My UI

`LayoutRequest` interprets supported wording locally. It evaluates chained instructions in order on a temporary layout, resolves “it” in the following instruction, and returns a single preview only when every step succeeds. `PersonalLayoutStore` holds an in-memory preview and atomically replaces one file per signed-in owner on Apply or Undo. Each file contains the applied layout, previous layout, revision and pending write ancestry. `AppRootView` binds the owner and retries through `SupabaseBackup.exchangeLayout` while active. On backgrounding, the runtime requests an iOS background refresh when a write is pending. iOS chooses whether and when to run it. The cloud exchange reads the owner’s revision and conditionally inserts or updates. Another device’s winning revision can be restored with the displaced local edit available through Undo. If combined consent blocks a pending upload, the exchange returns no row: the applied local revision and pending ancestry stay intact for a later authorized retry. Reads without pending edits remain available. See [cloud contract](SUPABASE.md#personal-layout-candidate).

| Control ID | Displayed control | Supported changes and underlying action |
| --- | --- | --- |
| voice, journal | Let’s Talk (waveform), Today’s Journal (calendar) | Opening tab, tab order, visibility and shared tab tint. End-to-journal navigation still uses the saved day. |
| mic | Talk microphone (mic.fill), also “microphone” or “Talk button” | Color, static glow, horizontal alignment, visibility, placement. Both placements use the same Talk mic action, failure messages and retry controls backed by the voice coordinator and offline recording queue. |
| calendar | Month heading, Today, previous and next arrows, date buttons | Week/month display, size, visibility and placement. Both placements use the root calendar selection and journal entries. Date rating colors are fixed. |
| rating | Rate Your Day | Visibility and placement of the current-day control. Yesterday’s rating retains its original eligibility. |
| journal.height | Journal | Full content height. Its plus button retains the journal addition action. |
| learned, tomorrow, right, wrong | Learned, Tomorrow, Things I did right, Things I did wrong | Show, hide, add back and rename. Each can move between tabs or above or below another reflection card. Ordinal destinations follow the visible tab order. Text and manual edits still use the same journal fields. |

Wake, Sleep, Rating, Study, Work, Reflection, history and all Settings destinations retain their existing actions. The calendar and Talk mic can move between tabs. Entry-bound text sections stay with the selected journal day.
## Lock Screen wake-up control

`WakeUpControl` keeps the existing widget kind and intent type. It uses a neutral Sleep / Wake label because WidgetKit does not promise a boundary-time refresh. The app's `LogWakeUpIntent` remains non-opening and always allowed while locked. App initialization supplies the existing account's `localJournalReady` guard and `offlineRecordingScope` closure to `WakeUpLogging.install` with the current default ModelContainer. Missing account scope/storage fails before save. No extension-side journal or deferred import is added.

`SleepWakeSchedule` in the existing shared intent file owns two validated local-minute boundaries, classification and logical journal date. A single encoded preferences value per account/device lives in the existing wake-up App Group; invalid/unavailable preferences read as the standard20:00–03:00 sleep window. Settings changes only those preferences and reloads the existing control. App scope changes also reload it. The intent snapshots scope/preferences at tap, so a stale control value cannot choose the wrong field. Custom non-wrapping sleep windows keep their own start date; wrapping windows attribute after-midnight taps to the preceding calendar day using Calendar day arithmetic.

`WakeUpLogging` commits the chosen wakeUp/bedtime field synchronously on MainActor, preserving nonblank times and manual edit versions, and queues existing cloud backup through the usual dirty flag. Optional `wakeCapturedAt` and new `sleepCapturedAt` retain initial instants locally; existing journal snapshot fields carry displayed wake/bedtime values. Sleep timestamp is an additive SwiftData property, not a Supabase column or cloud timestamp restoration claim. Per-kind, owner/day-labelled App Group receipts contain no journal/time text. The old receipt file is retained unused. Quiet Focus suppresses the notification; regular confirmed-save notifications retain Edit with explicit kind/day, including legacy wake notification compatibility. [Delivery and device gates](STATUS.md#lock-screen-wake-up-candidate).

## Backend HWMT original-source contract

`hwmt-runner/prompt.mjs` owns the complete analysis guide. `core.mjs` sends it on every single Responses request with exact original source strings; it validates user evidence, commits immutable batches and exposes optional Connection. `TypedJournalOrganization` captures new original Journal additions/snapshots; `SupabaseSnapshots` carries them as optional `typedSources`. `HWMTBatching`, findings restore/display and day-memory readers accept Connection. The old phone-only request explicitly keeps its four-area schema. SQL, activation and rollback constraints are in [HWMT backend](HWMT_BACKEND.md).

## HWMT travel time zone

`AppRootView` forwards `NSSystemTimeZoneDidChange` to the existing `SupabaseBackup.refreshHWMTBackend`; ordinary foreground and background sync already enter that path. `followHWMTTimeZone` conditionally patches only the owner’s zone/timestamp after a fresh read and account/consent checks. The original selected minute, consent, pause state, first day and journal identities remain unchanged. `CloudRecordContracts.HWMTBackendSchedule.updated_at` is optional for legacy decoding; reporting waits for a current server timestamp. [Limits and data contract](HWMT_BACKEND.md#travel-time-zone-reporting).

## HWMT fairness/capacity

The existing jobs table gains service-only checkpoint state and last-claim ordering. `claim_hwmt_backend` rotates owners and resumes frozen cohorts before new uploads. `core.runTick` bounds concurrency to four; each `runOne` performs one AI request for one complete input or one linked window. `pagination.mjs` partitions original UTF-8 bytes and projects compact numeric evidence references without changing persisted source IDs. `checkpoint_hwmt_backend` saves unpublished pieces under the same guards as finalization. `finish_hwmt_backend` preserves checkpointed prefix and publishes only the complete result. Existing native linked-batch restoration/disclosure needs no runtime change. [Contract and deployment bounds](HWMT_BACKEND.md#fair-scheduling-and-linked-capacity).

## Account entry and first-use consent

AppRootView gates personalized tabs on an admitted account and a recorded combined-service choice. AISharingConsent persists account-scoped agreement or local-only denial; SupabaseBackup coordinates setup and Settings changes. DailyEntry ownership uses the retained-store `supabase.localOwner` binding; OfflineRecording additionally stores its account scope. JournalAppRuntime wires consent synchronously at construction so cold wake intents cannot enter before the remembered choice is available. No SwiftData schema or retained-data conversion is introduced. [Delivery evidence](STATUS.md#customer-sign-in-flow).

### Verified-email customer admission

The candidate retains SupabaseAccountSession’s existing account acceptance and is_journal_owner compatibility RPC, but changes the private server helper to verified active Auth identities without manual customer approval. Existing tenant predicates, local-store pin, consent generations and SDK session checks remain. The legacy dashboard uses a separate restricted is_legacy_dashboard_user RPC; widening customer admission never grants operator roles or cross-user journal access. The retained owner_emails table serves that old dashboard audience and rollback, not customer enrollment. [Contract and verification](VERIFIED_EMAIL_ENROLLMENT.md); [delivery](STATUS.md#verified-email-enrollment).

## Derived journal embeddings

The embedding pipeline is server-owned: successful `journal_entries` saves mark/enqueue owner/day work, a dedicated Edge worker produces linked passages through OpenAI, and private jobs/chunks retain retry progress independently of native persistence. The queue follows existing HWMT lease conventions but has separate state and scheduling. Content fingerprints, grant/lease checks and privacy locks reject stale results. No native retrieval path consumes vectors yet. [Workflow, boundaries and rollback](EMBEDDINGS.md); [current delivery](STATUS.md#journal-embedding-pipeline).

## Unified execution and retained-work compatibility

`JournalAppRuntime` constructs one `JournalOrganizationService` shared by typed work and session completion. Session provenance determines available recovery evidence, not organizer selection. `VoiceConversation.hasMicrophoneRecording` interprets existing filenames at the compatibility boundary; its stored schema is unchanged. `Development/JournalUITestFixture` constructs isolated stores and injected organizer responses. `MirrorJournalApp.openContainer` is the only initial/retry store opener; malformed test markers cannot fall through to a default store.

Every server AI admission uses `_shared/talk-access.mjs`: verified account/session plus the exact account-owned combined-consent ID, rechecked before paid dispatch/delivery. Owner/test/daily mode selectors, hosted test markers and timed test/daily quota implementations are removed. The global provider stop switch remains an operational safeguard. `_shared/ai-request.mjs` owns the text operation contract. Existing WebRTC and full-audio transport configuration is retained to avoid silently removing microphone recovery; neither chooses a different account workflow.

`HWMTAnalysis` only drains frozen, already-enrolled source cohorts and explicit retained replacements. New analysis stays with `hwmt-runner`. The paused-consent handover waits for exact backup receipts, validates current source hashes, freezes local admission, and adopts owner/session/day/revision links into completed backend jobs before enabling the server writer. Superseded private prompt/audit jobs survive local cloud refresh but remain excluded from uploads. [Detailed scope, limitations and rollout](CODEBASE_UNIFICATION.md).

## Shared service continuation

The source now routes current and retained text endpoints into one durable queue, and WebRTC setup into the shared managed supervisor with independent watchdog. [Contracts, privacy/deletion boundaries, shutdown and recovery limits](DURABLE_JOURNAL_SERVICES.md). This changes neither GPT voice nor journal/receipt application. [Delivery and acceptance](STATUS.md#shared-call-supervision-and-durable-requests) remain separate from implementation.
