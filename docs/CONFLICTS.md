# Documentation conflicts resolved

**Document purpose:** Records how conflicting documentation was reconciled during the November 1 consolidation and subsequent repairs. Its numbered findings are historical explanations, not a current feature inventory or instruction to repeat old work.

November 1, 2026 documentation-only reconciliation. All original Markdown was preserved [byte-for-byte in History](history/README.md). Source establishes implementation; latest owner decisions establish intent. No app fixes, new device tests, migration or cloud uploads occurred in this audit.

| # | Conflicting claims | Resolution and authority |
| --- | --- | --- |
| 1 | README/card map says one card at a time; dated requirements say inline fields, then voice-first | Current root mounts Let’s Talk + Today’s Journal. Card/carousel files are legacy. `AppRootView`, `JournalView`. |
| 2 | Journal/AI Findings tabs vs voice/journal tabs | Use current labels and journal order: calendar → selected journal/reflection → history table. `AppRootView`. |
| 3 | Popup reader/Read whole day/Today opens rating vs owner rejects popups | Date selection reads inline; Today selects today. `JournalView`, `CalendarMonthView`. |
| 4 | Record in calendar, calendar hidden vs retained during record | Those were successive legacy layouts. Current live conversation has its own tab; diary tab has no recorder. |
| 5 | Old whole-day bold button/Next/Skip/carousel instructions vs one round direct action | Current `LiveVoiceView` uses one Start/End disc; Manual reveals hidden journal controls. Old geometry/history preserved, not active acceptance. |
| 6 | Settings under AI Findings vs voice settings | Let’s Talk → Settings → Cloud backup/OpenAI key. `LiveVoiceView`, `ConnectionSettingsView`. |
| 7 | Per-field OpenAI/Apple Speech/native SpeechAnalyzer described as current input | Current live speech-to-speech uses `LiveVoiceSession`; earlier recorders retained internally. Native recovery is not the main microphone path. |
| 8 | No Apple Speech permission/English-only/iOS 26 whole-day recording vs general app requirements | iOS 17 app, live OpenAI microphone; iOS 26 local speech assets needed only for recovery. Old capture-specific language/limits remain historical, not a new live-language support guarantee. |
| 9 | Development no-save default vs October 28 real journaling | Real saves default true; new sessions marked real, old unmarked talks excluded from recovery. `VoiceJournalCoordinator`, `VoiceConversation`. |
| 10 | Legacy Stop/review/Done vs automatic post-End commit | Live confirmed End extracts and applies automatically. Legacy review/audio export/Replace draft/Done controls are not current UI. |
| 11 | Append complete transcript vs formatted user-only diary | Current extractor keeps reported detail/repeats, omits greetings and assistant statements; original fragments remain local separately. `VoiceJournalExtractor`. |
| 12 | Rating always manual vs explicit voice rating | Owner must choose rating; current extractor accepts explicit spoken 1–5 as well as manual control. No AI mood-derived rating. |
| 13 | No automatic AI vs completed-day reflection | Completed-day foreground reflection now runs after recovery. No automatic weekly scheduler/bulk historical analysis. `AppRootView`, `VoiceReflectionPolicy`. |
| 14 | Analyze today button/once-today lockout described as active | `AIView` is not mounted. Current reflection is once per eligible completed day; extraction after each session has no daily quota. |
| 15 | Current-day/previous-seven analysis vs whole archive memory | Reflection takes up to seven prior entries; live context only today's suffix (12,000 characters). Full-history retrieval not implemented. `OpenAIClient`, `JournalVoicePrompt`. |
| 16 | Voice-processing echo cancellation claimed in implementation record vs capture probe | Default standard input; physical probe documented zero processed frames versus positive plain input. Echo/barge-in quality remains unverified. `LiveVoiceAudio`. |
| 17 | Background ends talk vs locked-screen continuity | Current root only cancels connecting on background; active talk continues. Owner confirmed locked audio. Actual audio interruption still ends it. |
| 18 | Lock Screen/signing/physical confirmation pending vs later successful results | Preserve chronology in History; current Status records installed widget and owner's “Panel appears and End works.” Signing state today remains unverified. |
| 19 | Microphone still unconfirmed vs later owner “Yes, it speaks” | Audible physical conversation confirmed; do not extrapolate all route/smoothness/interruption acceptance. |
| 20 | October 3 token mismatch, missing receipt and pending rows left as open blockers vs later repairs | October 3/4 live auth/receipt/date matching repairs and readback supersede earlier blockers. Fresh deployment/real-talk upload remains unverified today. |
| 21 | Changing row counts/table ranges/test totals reported as simultaneous current values | Counts/results are dated observations. Latest preserved activation health: 141 dates/128 imported/zero pending on October 28; no fresh runtime count asserted. |
| 22 | Save/zero pending/configured key treated as end-to-end proof | Separate migration, local saved, credential present, actual matching-date server receipt and phone sound. New real-talk production receipt remains open. |
| 23 | Exact 23:59 automation vs iOS background scheduling | Foreground timer/request earliest 23:59; background timing OS-controlled. `NightlyBackup`, root/app background handler. |
| 24 | Two-day edit rule claimed universally vs voice recovery apply | Keep owner rule in Requirements; Status flags missing guard in `VoiceConversationStore.apply`. No silent permission to rewrite old history and no code fix in this task. |
| 25 | Design promises per-field fragment provenance, processing revisions and heard/unheard tracking vs actual models | Describe actual session/event fragments, quote evidence and session receipt. Fine-grained linkage/playback history are gaps, not implemented claims. |
| 26 | Design says follow useful topics/avoid repeats vs owner reports topic loop and silence guide reinforces last topic | Natural guide is implemented; explicit topic/coverage controller not implemented. Two–three exchange preference retained as desired behavior, not guaranteed. |
| 27 | Deeper reflection can refresh late entries vs current once/day records | `sourceUpdatedAt` retained; no reachable refresh action. Record as deferred, not an available button. |
| 28 | Local raw data described as full backup vs Sheets mirrors journals only | No raw cloud/device-loss recovery claim; no automatic cleanup or end-to-end encryption. Provider `store:false` is not zero retention. |
| 29 | Legacy 30,000-character cap/300-point editor vs live extractor | Those belong to legacy draft UI/categorizer. Live extractor has 4,000 output tokens/no explicit input gate; long-talk completeness unverified. |
| 30 | “No backend/accounts” vs latest Supabase request/MCP registration | Supabase requested in intent; app still SwiftData + Sheets/direct OpenAI. Auth/RLS/migration not implemented, MCP OAuth completion unverified. |
| 31 | Training/feedback/memory discussed as if immediate capability | Dashboard explicitly deferred; feedback does not auto-train weights; no retrieval/profile/spoken End/wake phrase implementation. Latest owner requests retained as open decisions. |
| 32 | Old journal repo/export paths vs Xjournal/root project | Canonical private Xjournal remote and root Xcode project; obsolete outputs export excluded. AGENTS retains standing commit/push/privacy rules. |
| 33 | Old optional notification authorization copy vs owner stop request | Current startup removes reminders and does not request notification permission; Live Activities/background audio distinct. `NotificationScheduler`. |
| 34 | Stacked “override takes precedence” sections with conflicting acceptance lists | Living Requirements/Architecture/Status/Decisions now have distinct ownership, explicit gaps and linked history; no chronological override resolution required after compaction. |

The preserved original documents contain past constraints and non-goals in full, including superseded no-save/native-recording/review/old-tab requirements. Current [Decisions](DECISIONS.md) maps their replacements instead of discarding them. Proposals from chat (Supabase privacy recommendations, training dashboard, memory and wake phrase) remain proposals/open work, not owner-approved details or shipped features.

## Follow-up repair disposition

The log above describes the documentation-only audit at commit `67a1c5f`; it remains the reconciliation record. Subsequent code repairs close items 24 (date guard), 27 (explicit stale refresh), 29 (bounded extraction) and part of 25 (per-section fragment links). Item 26 now has periodic app-side steering and revised silence instructions, with conversational quality still unverified on phone. End/Start finalization is also bound to its original session. Current proof and remaining gaps live in [Status](STATUS.md), not additional overrides in Requirements.
