# Decisions and owner constraints

**Document purpose:** Explains why important owner and engineering choices were made and which choices replaced earlier ones. Requirements own current intent, Architecture owns implemented structure, and Status owns delivery evidence.

This ledger explains intent; [Requirements](../REQUIREMENTS.md) owns active behavior, [Status](STATUS.md) tracks delivery. [Preserved originals](history/README.md) retain every earlier requirement, non-goal, brief and acceptance record; superseded does not mean deleted.

## Active

### Verified email replaces manual customer approval

The owner explicitly rejected having to approve each new customer and chose public registration directly. Confirming an email through Supabase Auth is sufficient identity confirmation for customer admission; verified active users still receive only their own journal and must separately grant combined AI/cloud consent. This supersedes the invitation-first account policy. TestFlight installation invitations remain unrelated. The old list remains restricted to the legacy dashboard and rollback; operator access remains separate. Code approval does not authorize production migration, public Auth configuration, deployment or merge. [Contract](VERIFIED_EMAIL_ENROLLMENT.md), [delivery](STATUS.md#verified-email-enrollment).

### Recording cleanup cancelled by owner

The owner explicitly cancelled the demo recording cleanup associated with PR #37. Closing the PR represents a decision to abandon that work, not evidence of a missing feature that Codex should complete. Do not recommend, remind about, reopen or resume recording cleanup or PR #37 unless the owner explicitly asks again. Earlier deletion approvals and cleanup delivery proposals are superseded. Existing ordinary retention/recovery rules remain unchanged; this documentation change deletes no recordings or journals. See [current status](STATUS.md#cancelled-demo-recording-cleanup-pr-37).

The owner clarified that one combined consent is required for AI processing and cloud saving. Cloud-only saving without that consent is outside the product. The prior PR #47 cloud-only compatibility path was an agent interpretation, not an owner decision, and is removed. Legacy flags cannot substitute for the combined disclosure. Withdrawal preserves all existing data while blocking new phone requests/uploads and requesting acknowledged server withdrawal.


| Decision | Reason / boundary |
| --- | --- |
| Invitation beta, public sign-up at launch | One email sign-in flow serves both enrollment stages. Installation invitations and app-account access are separate. Live public enrollment still requires its release checks and approval. [Requirements](../REQUIREMENTS.md#enrollment-and-sign-in). |
| One underlying implementation, roles deferred | Owner approved codebase unification: remove owner/test/daily modes and personal implementations while retaining each user’s data, consent and recovery. All new analysis is server-owned; retained phone jobs drain before exact source adoption. Existing transport capabilities remain until equivalent recovery is verified. [Scope and delivery](STATUS.md#codebase-unification). |
| Multiple users, each with their own account and private journal | November 26 owner direction replaces the personal-only product assumption. Existing experience and GPT voice remain. Personal archives and repairs are explicit migrations, not onboarding. Per-user isolation and consent apply to every workflow; membership does not grant operator access. [Requirements](../REQUIREMENTS.md#accounts-and-privacy), [remaining gates](STATUS.md#multi-user-direction-review). |
| Automatically organize new typed additions after saving their original wording; yesterday rating appears while unrated | November 12 supersedes the earlier AI-free typed-save decision. Original destination text stays saved, existing manual values/edits are protected, and organization uses the existing model separately from voice. November 11 existing journal is explicitly approved for one enrollment, not a general historical scan. [Recovery](ORGANIZATION_RECOVERY.md#typed-additions). |

| SELF TALK is the product and user-facing name | Owner-selected name. Preserve com.aneet.mirrorjournal, signing, internal module/executable/build paths and existing data. Availability/trademark clearance and live listing changes remain separate. |
| Retire historical raw test data; retain all organized journals and HWMT findings | November 9 scope choice replaces whole-history conversion. Keep current schema-4 session sources and their active receipts; remove old formats after verified backup, dependency tests and exact action-time approval. Retained phone copies must not resurrect deleted cloud tests. No automatic deletion of journals, findings, profiles or phone audio. [Plan](LEGACY_SESSION_RETIREMENT.md). |
| One full transcript, one organizer request and one session receipt | November 8 owner decision supersedes chunk/section retries and sentence-ID matching. gpt-6-luna arranges original wording; structure/type validation only. Conditional microphone recovery appends unchanged text, with its approved start position outside the transcript. Two transcription retries; two-day cleanup cadence. [Contract](FULL_TRANSCRIPT_IMPLEMENTATION.md). |
| Latest-build review preserves useful recovery, not obsolete binary compatibility | November 7 full brief prioritizes durable user decisions, a coherent reader and justified cleanup. Retained history must stay retrievable/restorable; the earlier empty-view archive proposal is superseded. Imported history and recordings are not automatically demo data. Production mutations and uncertain deletion retain exact-scope gates. [Review and remaining priorities](LATEST_BUILD_REVIEW.md). |
| Explicit OpenAI sharing choice is separate from microphone/backup approval; server HWMT has its own consent | First-release privacy checkpoint. Default deny on phone and server candidate; keep non-AI journaling and pending work. Consent is not server credential security or public-account locking. [Design](AI_SHARING_CONSENT.md). |
| Technical diagnostics are bounded app-only metadata, locally collected with controls; remote transfer is separate | Owner requested an offline trace for Codex/dot. Exclude content/keys, preserve voice/save behavior, and do not equate journal backup consent with log-upload consent. [Contract](DIAGNOSTICS.md). |
| Personal sleep/wake context is descriptive and evidence-linked, separate from HWMT scheduling | Owner wants timing understood relative to each life. Keep ambiguous AM/PM, sparse recent data and imported provenance visible; no universal norm, inferred duration or bedtime scheduler. [Contract](PERSONAL_TIMING.md). |
| Only Health, Wealth, Mood and Time in AI findings; exact Things I did right / Things I did wrong labels | November 2 owner correction supersedes extra reflection sections and shortened Good/Bad labels; preserve old local fields, do not display/upload them. |
| Small native implementation, one agent, targeted fixes, no unnecessary dependencies; product name SELF TALK | Reliability and low friction before extra features. GitHub Xjournal receives each completed verified change. |
| Live conversation is the main screen; journal tab contains calendar → organized day/reflection → past-entry table | Owner wants one round action and to read the whole day inline. No routine popups, extra tabs, tutorial copy or exposed transcripts. Manual controls hidden until requested. |
| Optional ten sections, own 1–5 rating, compact scalar rows and large journal | Preserve owner's established journal structure. Numeric/time input for scalars; legacy text survives until edited. Calendar colors communicate rating, not AI scoring. |
| Today/yesterday manually editable, older dates read-only, future disabled | Historical integrity. Conversation date pinned across midnight; expired pending talks now remain held locally without editing locked dates. |
| Append every new session and intentional repeat; deduplicate jobs/events only | Repeated stories can carry information. Latest clear explicit scalar wins; never infer values or convert assistant suggestions into facts. |
| Save received raw conversation locally, extract after End, contextual HWMT after the 1,200-word minimum and genuine End | Preserve a complete story; short ended sessions combine and day-end catches up. Raw capture, extraction and reflection are separate jobs. |
| Real journal capture restored October 28; old development talks excluded | Dashboard postponed; new real talks marked explicitly. Preserve old records without processing unmarked tests. Explicit preview instances may still opt out. |
| Friendlike masculine voice, brief reactions, natural pauses, limited follow-ups and return to day | Owner rejected doctor-like questioning and topic loops. Generic reusable guide now; personalized interaction script later. |
| Locked-phone conversation plus native timer/status/End panel | Active background audio is not itself a visible Lock Screen interface. Public metadata only. |
| Supabase-first single-day voice recall | November 3 owner approval: combine all five sources, local-time date handling, keep a per-call selected-day cache. Owner’s follow-up requires repeated date switches and conversational year context: selected year, otherwise current local year; speak the resolved date and accept corrections. Read-only; no UI, cross-date search/trends/comparisons or guessed memories. Full-history semantic retrieval remains deferred. |
| GPT voice only for all speech | Owner explicitly reverted the unshipped iPhone reader on November 3: never use system speech, including exact reading. Preserve natural GPT conversation and repair readback through its existing voice path. [Superseded draft](history/2026-11-03-system-reader-reverted.md). |
| Notifications off (October 17 request) | Clear existing reminders; background sync/Live Activity are separate mechanisms. |
| Private archive is personal Debug-only, never in Release or Git | Idempotent migration/import, preserve all 128 dates, manual changes, intentional clears and corrected hyperlink text. Prior Sheet upload approval persists for that destination only. Release no longer auto-seeds private owner history; originals and existing stores are preserved. [Packaging gate](RELEASE_RESOURCE_PRIVACY.md). |
| Import all supplied 2026 DOCX records and explicit “all day” ratings | Owner requires no omitted/mixed dates. Preserve missing ratings as unset; ask about backwards/blank/period dates and out-of-range 0 rather than guessing. Source content/assignment rules stay private. Historical import is an explicit exception to ordinary date editing, with baseline checks and idempotence. |
| Authenticated AI routing in every build | Unification supersedes the personal Debug exception. Existing Keychain records are retained unused; no key setup or direct provider fallback remains. No automatic provider/model/key changes. `store:false` is not zero retention; local-only journaling stays available. |
| In-place upgrades without new phone-to-Mac snapshots; preserve data and flag cloud-coverage gaps | Owner supersedes routine pre-install Mac copies. Use existing Supabase acknowledgments with explicit unsynced/audio/local-only risk disclosure; no resets/uninstall or deletion of existing backups. [Device-update policy](DEVICE_UPDATE_POLICY.md). |

## Historical daily append contract (November 4; raw daily projection superseded)

Owner requires chronological, atomic, idempotent daily append. Keep one daily journal and one derived daily conversation record, with complete sessions and ordered user/GPT turns. Preserve raw capture pieces as recovery evidence rather than treating tiny pieces as the readable chat. New sessions add reflective text; retries do not duplicate it. Scalars remain one explicit value per date; later chronological reports/corrections win, with manual edits/clears protected. The earlier once-per-completed-day cadence is superseded by the owner-approved contextual HWMT decision below; no additional AI sections are added.

## Session source: current owner decision

The owner superseded the earlier one-owner/day raw-dialogue target with one row per Talk-to-End session. Assemble original speaker turns on the phone without AI rewriting. Keep exact caption pieces/proofs locally; the cloud session contains assembled turns, not a duplicate collection of small caption events. Periodic, speaker-change and End checkpoints update that same row with revision acknowledgements. The daily organized journal remains independent and receives user speech only. Development history does not dictate the new protocol; it remains readable and protected from unapproved deletion. [Implementation/rollout](TURN_CAPTURE_STAGE.md), [evidence](VERIFICATION.md), [preserved prior decision](history/2026-11-06-daily-source-superseded.md).

## Superseded choices (preserved, not active)

| Earlier choice | Replacement |
| --- | --- |
| Model-generated value plus mandatory exact supporting quote | Owner replaced it with sentence-ID placement and app-side copying; retain old receipts/diagnostics unchanged. |
| All extraction chunks must validate before one journal commit | November 4 section recovery: independently validated additions/checkpoints commit atomically; one final immutable receipt after resolution. Earlier whole-result behavior caused unrelated valid sections to be discarded. |
| Per-field voice cards, Next/Skip → swipe carousel → alarm-like stacked scrolling | Inline compact fields with Manual toggle, then live voice as a separate main tab. No carousel now. |
| Popup date reader / Today opens rating | Inline date selection; Today selects today's journal. |
| Journal + AI Findings tabs, manual Analyze today once/day | Let’s Talk + Today’s Journal; eligible completed-day automatic reflection. Legacy AI view retained internally. |
| Apple per-card speech → OpenAI card transcription → iOS 26 whole-day SpeechAnalyzer record/review/Done | GPT live conversation/automatic post-End extraction. Native transcription remains an interrupted-audio recovery helper. Legacy 300-point transcript editor, review controls, 30,000-character cap and English-first capture belong to that old path. |
| Record inside calendar, calendar hidden during recording → calendar retained during inline recording | Live voice now owns its own tab. Journal calendar remains in journal tab. |
| Production VoiceProcessingIO / echo cancellation | Standard capture after physical probe: processed zero frames, standard 148,800 in three seconds. Playback cushion retained; route/echo quality still requires checks. |
| October 27 development default: never save talks | October 28 explicit real-journal activation. Old no-save brief is historical, not a runtime instruction. |
| No automatic/background AI or historical analysis at all | Completed-day foreground reflection now implemented. No weekly scheduler or imported-history bulk analysis. |
| No account system/new backend | Owner explicitly approved the Supabase plan on November 2, including email sign-in, owner RLS and one official client dependency. MCP registration alone was not implementation authorization. Multi-user product expansion remains out of scope. |
| Earlier organization omitted greetings and lookup questions | November 15 clarification retains every user utterance, including greetings and historical discussion; assistant text remains context, not user facts. |

## Requested / deferred / proposed

- Owner-suggested LiveKit evaluation: [native Swift SDK](https://github.com/livekit/client-sdk-swift) and [GPT-Live integration](https://docs.livekit.io/agents/models/realtime/gpt-live/) are relevant candidates for stronger audio processing and local speech-based playback interruption. Current upstream Swift audio documentation describes platform/WebRTC processing choices; any candidate release must be pinned and verified, not assumed from main-branch documentation. The GPT-Live model still controls its own generation; the integration explicitly lacks response cancel/truncation and requires an explicit VAD for framework playback barge-in. Full room/agent adoption would require connection hosting, owner-token authentication, transcript/recovery adaptation, privacy/dependency review and reconciliation with pending credential/consent work. It remains a proposal, not an added dependency or deployed route. The current small coalescing fix preserves native transport and GPT voice. [Evidence](VERIFICATION.md#conversational-interruption-follow-up).

- Memory: single-day, user-requested Supabase recall is now approved/implemented. Historical journal/transcript backup already exists. Context/people semantic search, comparisons and broader memory remain deferred. Earlier examples never establish today's facts.
- Agent feedback: owner wants comments, ratings and preferred replies; sample Elo dashboard is a reference. Proposed separate test conversations, per-reply corrections, use-when examples, assembled guide, versions/drafts/activation/retest/rollback. Not automatic model training; no dashboard yet. Owner explicitly paused it for real journaling.
- Spoken close must invoke an actual app action, not just a goodbye. Custom “Hey Journal” launch requested; Siri/Vocal Shortcuts discussed, not an always-listening app implementation.
- Supabase approved November 2: single owner with email sign-in, journals/four AI pillars/full both-speaker real transcripts, local audio, Sheets backup at that time. Later decisions retire Google sync and approve a separate read-only personal dashboard; the feedback/training dashboard remains deferred. See [backend](SUPABASE.md).
- Original broad ambition included voice-led pattern tracking, yesterday/week/fortnight/month comparisons and weekly summaries. These are preserved future direction, not a shipped weekly scheduler or goal-planning system. Current reflection is only evidence-bound Health/Wealth/Mood/Time, no extra sections or pillar scores/diagnosis.
- “Finish day” and private conversation backup remain design options. Explicit stale-reflection refresh is now implemented only inside the existing disclosure, with a paid-service label; it does not add a required journaling step. App Store release, general accounts/productivity platform and automatic retention cleanup are outside current delivered scope.

## Historical interrupted recovery decision (November 5; replaced by November 8 full-transcript contract)

Owner authorized prompt on-device recovery once interrupted capture stops, durable resumption after suspension, conservative comparison with Live captions, explicit retry and two-day audio fallback. Reuse the existing transcriber; never promise complete acoustic recovery. Preserve caption speaker identity and repetitions; differing whole-file recovery requires review instead of an inferred exact merge. Existing recordings remain protected pending exact deletion approval. Newly enrolled recordings expire after 48 hours only when recovery and journaling are resolved; report holds rather than destroying unresolved evidence. This supersedes indefinite retention for eligible new recordings only.

## Historical daily-caption authority during the bridge stage

Use validated v2 daily rows for caption evidence while retaining original conversations/receipts for mutable organization and recovered-text metadata. Embedding those mutable fields in an immutable closed turn snapshot would freeze later recovery/organization changes. Reader and upload allowlists remain separate; source disagreement blocks rather than overwrites. Missing/open metadata remains an explicit hold. Old fragments stay until hosted catch-up/reader/restore and device acceptance prove the transition safe.

## Preserve civil journal identity separately from absolute timestamps

Restore must preserve both the explicit original journal day and the exact original Date; receiving timezones must not normalize either. A nullable local-only conversation pin carries that identity without changing existing backup JSON. Legacy pins require explicit strong evidence; no current-calendar guess or automatic historical redating. UI anchors are derived for display only. Unknowns are held with a warning, never discarded or reported fully backed up. The additive local schema is verified on synthetic migration/reopen; phone installation follows the [device-update policy](DEVICE_UPDATE_POLICY.md), without new phone-to-Mac snapshots.

## Historical explicit reconciliation of late legacy sources

Ordinary closed checkpoints remain immutable. The owner-authorized saving integration adds a separate reviewed source-reconciliation API: it may add only complete, exact legacy fragments already stored for that session, preserving prior raw proofs, speaker wording and all non-derived metadata, guarded by both observed revisions. This repairs the v2-first/legacy-later gap without weakening normal capture or inventing a merge. Turn regrouping is derived and may change when previously missing opposite-speaker evidence arrives. The app does not automatically rewrite a closed phone outbox. The staged reviewed-copy workflow discovers the repair, keeps original outbox facts plus verified server copies, and explicitly selects an effective lineage; source projection can remain held when a journal/recovered source is already chosen. Engineering cutoff/catch-up and physical acceptance remain required before activation.

A separate confirmed original-date review may pin identical local/cloud conversation evidence despite unrelated journal conflicts. It does not restore those journal fields, override strong date conflicts, guess a date or provide a general conflict editor. [Verification](VERIFICATION.md#sdk-source-reconciliation-and-narrow-day-recovery-november-5).

## Historical reviewed profile baseline (November 6; later sampling and decision backup extend it)

The owner requested evolving journal-derived context for Talk and authorized the seven improvements. This local stage chooses explicit-statement rules and human acceptance rather than a model-written ABOUTME that silently becomes truth. Corrections, dismissal tombstones, original evidence and review changes are retained; same-category differences are broad flags, not inferred contradictions. Sharing accepted items with the existing GPT voice agent is optional and defaults off. Profile storage remains local-only and disclosed; cloud profile backup, deeper extraction and older-history catch-up remain later decisions. This supersedes only the earlier recent-context-stage deferral of profile work. [Implementation contract](PERSONAL_PROFILE.md).

The reviewed, default-off, local-only English baseline is an implementation stage, not an owner decision to replace the requested automatically evolving understanding. The continuation repair changes only completeness/progress handling: persistent fingerprint-bound positions span fields/relaunch, and full-day completion requires reaching every field end. Automatic acceptance, broader language/semantic extraction and cloud profile recovery remain unimplemented; no sharing behavior is silently activated.

Held scan metadata is retained separately from admission: seven dates are probed per pass using a durable round-robin position, while healthy recent work can start. This avoids silently dropping unavailable sources or using an unbounded source read to escape the old seven-slot deadlock. Metadata growth remains an explicit local-storage limit; retrospective discovery and oversized-sentence clause extraction remain unimplemented.

## Privacy and retention scope (November 6)

The owner’s two-day audio fallback and earlier 30-day phone-transcript intent are retained as intent, not a claim deletion is active. This stage strengthens new-file protection, durable recovery decisions and owner checks without deleting current data or enabling transcript pruning. New audio uses protection until first authentication to support ongoing locked-screen capture/recovery, with physical-device proof still required. Existing recordings/SQLite protection and backup completeness are not silently assumed. [Current privacy/backup contract](PRIVACY_BACKUP.md).

Recovery selection is now a recoverable intent protocol rather than assuming SwiftData and JSON commit atomically. Incomplete/mismatched choices require explicit review/retry, keeping both sources and audio held. Keep existing restores the pre-intent selection (which may itself be earlier recovered text), not a newly projected unconfirmed candidate. Legacy recovered sources without decision evidence are held conservatively. This changes confirmation safety, not journal history or automatic retention activation. [Limits](INTERRUPTION_RECOVERY.md).

The local voice-opening refinement preserves the owner-approved conversational style and GPT voice: clock/context describe available evidence, never familiarity or first-ever-use certainty. A 15-second lookup deadline favors continued conversation over waiting indefinitely; a user may explicitly retry a slow result. This does not guarantee that model-generated speech already started can be stopped by a context append.

## Automatic dated-report context (November 6)

The owner explicitly requested useful context without approving every statement, starting after about a week of journal history. The new local stage therefore shares bounded exact past-report samples automatically after seven eligible days within 28, with its own default-on disable control and source-linked corrections/dismissals. This changes automatic startup selection, not the older accepted-item switch or GPT model. Seven nonconsecutive eligible dates within a bounded window avoids requiring daily-perfect attendance; it is an implementation readiness rule, not proof of understanding. Fresh source sampling avoids another paid extraction/model dependency and unsupported personality synthesis. It also limits relevance and long-term understanding; those remain explicit gaps. A single app startup provider replaces raw recent-note selection so controls cannot be bypassed by that path. Original journal recall remains separate. [Contract and limitations](PERSONAL_PROFILE.md).

## Historical durable canary and retained-source rollback (November 6)

A launch-only flag cannot support ordinary canary relaunch or safe rollback of pending source visibility. Capture admission and checkpoint uploads therefore have separate persisted controls in the existing atomic archive. Loading/recovery never depends on enabling new capture. Disabling capture also pauses uploads conservatively, and a later re-enable does not silently override that explicit pause. No cancellation claim is made for a request already sent. Legacy backup remains independent until its own verified cutover. Default capture stays off, and this decision authorizes no hosted deployment or installation. [Contract](TURN_CAPTURE_STAGE.md#current-local-implementation).

## Contextual HWMT after End

The owner replaced the exploratory 100-word proposal with a configurable 1,200-new-user-word minimum. A pause or reaching the count is not an End. Normal eligible ended dialogue goes together, both speakers labeled; small sessions accumulate within the day and day-end attempts the remainder. Optional pillars and source-linked model wording replace mandatory once/day journal-only reflection. Existing raw capture, sentence placement, GPT voice and model remain. The local implementation uses atomic local batch receipts plus existing daily_findings JSON/CAS, with conservative capacity-linked continuation and explicit correction review. No learned-bedtime or About User work is included. Background execution is best effort, not a closed-phone guarantee. [Contract, costs and release limits](HWMT_BATCHING.md).

## Adaptive Talk context

Owner approved seven randomly selected historical dates in the previous 28 days, Journal/For tomorrow sources, imported/typed notes without voice receipts, foreground preparation, and separate supplemental saved user speech. A shorter purpose-led guide and soft elapsed-time/quiet cues replace repeated procedural steering. Existing GPT voice, requested memory accuracy, source controls and persistence receipts remain. Per-user conversation scripts remain deferred. See [verification and implementation limits](VERIFICATION.md#adaptive-talk-context-and-guide).

## Initial memory and lookup continuity
Owner requested the researched initial-memory/cache/progress/diagnostics recommendations after build 20's physical test showed weak recall, missing lookup acknowledgment and scratches. Startup reference data now belongs in initial input; broader history remains bounded and exact records remain retrievable. Local structured journals can answer without an extra selector call, while explicit cloud dialogue/findings and refresh retain provenance validation. Automatic acknowledgment suppression is replaced by truthful short progress. Playback queue handling is revised conservatively and instrumented; acoustic resolution requires physical acceptance. Existing GPT voice and source controls remain.

## User speech during historical recall (November 15)

The owner confirms full session capture works and requests that lookup questions and subsequent discussion also appear in the organized Journal. Journal therefore retains every user utterance with original order, wording and temporal qualifications; it is not restricted to autobiographical statements about today. Assistant readback and historical facts supplied by tools are context, not user speech or today's values. Full source input, structural-only validation, atomic receipts and existing completed journals remain unchanged. This clarifies organization scope without authorizing historical rewrites or automatic paid retries. [Contract](ORGANIZATION_RECOVERY.md).

## Google Sheets retirement

Owner requested removal of the obsolete Sheets integration. Supabase remains the cloud backend; retain local schema fields, existing credentials and external records. This supersedes the earlier pause/continued-mirror decisions. See [retirement](SHEETS_RETIREMENT.md).

## Workflow ownership restructuring — approved and merged in PR #30

The owner approved a behavior-preserving, dependency-ordered restructuring after whole-codebase assessment. Keep proven Live/audio/recall, storage codecs, profile, HWMT, gateway and dashboard boundaries. Centralize process lifecycle in JournalAppRuntime; separate account authority, cloud reads, checkpoint transport and snapshot storage behind the existing observable façade. Move closed-session completion into a workflow and share organizer dispatch/admission with typed jobs. Preserve source/receipt/schema/voice contracts.

Use private state, immutable dependency injection and MainActor isolation where they prevent accidental ownership changes. Do not create packages, generic interfaces or new stores merely for separation. Cloud SDK access remains internal rather than an exclusive capability boundary. Separately durable ledger/network/SwiftData stages are not one atomic transaction. [Resulting architecture](ARCHITECTURE.md#workflow-ownership-after-restructuring), [implementation and verification](WORKFLOW_IMPLEMENTATION.md). This decision does not activate hosted services or change production data policy.

## HWMT full-guide original-source decision

The November 26 owner request adds optional Connection after the four areas and requires one backend model call containing full instructions plus original typed Journal/finalized Talk input. This supersedes four-fields-only intent for backend findings; it does not authorize other invented categories, journal rewriting or historical reconstruction. Preserve original typed Journal sources prospectively, separately from organized output. Local legacy HWMT retains its four-area request. Activation/compatibility gates live in [HWMT backend](HWMT_BACKEND.md).

## One control for sleep and wake

The owner chose one existing control whose actual tap time selects sleep or wake, with defaults sleep20:00–03:00 and wake03:00–20:00 in the phone's local time zone. After-midnight sleep belongs to the previous evening's journal. User-adjustable sleep/wake starts partition the day and remain account-specific local preferences. Preserve first values and repeat feedback; do not infer sleep from inactivity or add an AI call. The control label stays neutral because system refresh is not guaranteed at a clock boundary. Earlier wake-only/temporary-Edit control behavior is superseded for this candidate; the stable intent/widget identity is preserved. [Requirements](../REQUIREMENTS.md#lock-screen-wake-up-logging).

## Automatic travel time zone

The owner requested automatic following of the current phone time zone while retaining the selected HWMT local run time. This supersedes the previous requirement to save the schedule again after travel. Use the existing metadata transport with stale-update and consent protection; no location permission or new backend service. Offline/suspended reporting delay and multiple-active-device ambiguity remain explicit limits. [Implementation](HWMT_BACKEND.md#travel-time-zone-reporting).

## Oversized HWMT input and fair scheduling

The owner approved fixing cross-user scheduling and explicitly chose “Process oversized days in linked pieces, one AI call per piece.” This supersedes one-call-only intent for oversized input; normal input remains one call. Preserve original text, checkpoint confirmed pieces, isolate unpublished results and retain all earlier findings. Numeric evidence references remove the enum-size failure without weakening source/speaker validation. Use existing job/batch architecture; no new content table or automatic historical migration. Production SQL and worker activation require separate concrete approval.

## First-use account and consent ordering

The owner requires sign-in first, combined AI/cloud choice second, then journal access. Declining preserves account-bound local journaling; the remembered choice can change in Settings. This supersedes PR #47 head consent-before-authentication ordering and retains the combined-only policy (no cloud-only grant). Existing-account migration and operator access remain distinct. [Delivery](STATUS.md#customer-sign-in-flow).

## Daily journal embedding scope

The owner approved all displayed daily journal sections, automatic updates on text changes, linked chunks and pipeline-only delivery. Historical catch-up remains off pending scope/cost review. Use OpenAI `text-embedding-3-small` with explicit float output and default 1,536 dimensions; preserve saved journals independently of embedding failures. A journal-specific durable jobs queue follows existing backend lease conventions; adopting pgmq/webhooks is not necessary for this first pipeline. The dedicated secret's actual name is `OPENAI_EMBEDDING`. [Contract and rationale](EMBEDDINGS.md); [delivery](STATUS.md#journal-embedding-pipeline).

## PR66 backend hosting and bounded rollout

The owner selected Railway, approved Hobby within a $60/month operating budget, and accepted the available daily physical backup without a new export or restore rehearsal for the four specifically reviewed PR66 migrations. This accepts the uncovered intervening-write and unrehearsed-recovery risk for that scope; it does not authorize future migrations, destructive retirement or production restore. Backend rollout is approved with new AI work disabled afterward. Paid provider acceptance, main merge, phone installation and public activation remain separate. Preserve the600/18,000-second UTC-day policy and the same implementation for every account. [Execution scope](PR66_EXECUTION_SCOPE.md); [actual delivery](STATUS.md#pr66-backend-execution).
