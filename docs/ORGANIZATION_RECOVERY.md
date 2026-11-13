# Journal organization and recovery

[Requirements](../REQUIREMENTS.md) · [Implementation](FULL_TRANSCRIPT_IMPLEMENTATION.md) · [Verification](VERIFICATION.md)

## Current local implementation

`FullTranscriptOrganizer` sends one `gpt-6-luna` Responses request containing the complete finalized speaker-labelled script. The same script is stored in Supabase. There is no separate user-only transcript, shortened dialogue context, sentence-ID payload or chunked request. The owner’s field prompt and organize-only instruction require original wording without paraphrasing, summarizing, grammar correction or omitted detail. Assistant speech provides context, not personal facts. This is journal organization, not profile extraction or HWMT analysis.

The response has nine string fields and numeric-or-null rating. Only structure/types are validated; semantic placement and wording compliance are entrusted to the model. Mocked requests prove greater-than-100,000-character input survives intact; actual provider quality, capacity, duration and cost are unmeasured. A failed/incomplete response leaves the whole job pending.

## Durability and application

The finalized package is frozen locally and must have a matching raw session/revision acknowledgment before organization. The full provider result is persisted before applying it, so a later local save failure can retry application without another model request. One transaction saves the journal, per-session receipt and applied status. Chronological projection preserves other sessions and manual edits. The receipt carries its exact source revision; joint journal/receipt cloud acknowledgment is durably recorded before successful audio becomes eligible for cleanup.

A missing final transcript acknowledgment on a canonical pending/interrupted session now persists local conversation state `awaitingTranscriptAck`. Initial and periodic foreground checkpoint sync are followed by a separate owner/scope-checked organization pass, independent of the audio ledger's queued/resolved phase. It requires the exact acknowledged revision and existing outbox owner/hold guards. The marker clears durably before organization starts, so provider failures do not introduce paid retries on every timer tick; existing explicit/activation recovery remains. The normal foreground cadence is about 30 seconds while idle, not an iOS background-execution guarantee. A missing owner, active Talk, stale revision or source hold postpones the pass. Legacy partial-save states and their missing-progress holds are never replaced by this marker. No cloud metadata, new table or deletion is introduced.

Eligible closed legacy local sessions are adopted into the existing outbox. Old partially applied checkpoints are retained; replacing their partial contribution is held if it would overwrite a manual edit or the checkpoint is missing. Unknown prior organization on restored records stays held. These are historical integrity checks, not sentence/quote-matching rules for the new organizer. Today/yesterday edit restrictions and owner approval/pause remain.

## Retirement and compatibility

The old chunk request/extract transport was removed after replacement tests passed. Historical checkpoint models, projection helpers and old source-choice readers remain because saved data still uses them. [Prior contract](history/2026-11-08-organization_recovery.md) is historical only. New interruption handling is described in [Recovery](INTERRUPTION_RECOVERY.md).

Production rollout and build-10 installation, the real synthetic model test and physical normal-End/interruption evidence are recorded in [Status](STATUS.md) and [Verification](VERIFICATION.md). Local ledgers are not a complete cloud backup; losing the phone before acknowledgment can lose unfinished work. Simulator tests alone do not establish real model or physical acceptance.

Talk distinguishes a completed local journal from unrelated source review. Known phone/cloud holds identify their journal dates and direct the owner to Supabase settings; actual caption-storage failures and current processing/network errors retain the retry path. A local saved result does not claim a journal cloud acknowledgment. Source holds remain intact and do not become eligible for cleanup merely because another conversation succeeds.

## Typed additions

Journal “+” now saves the exact addition in its selected field and an embedded local job in one transaction. It then requests normal journal backup and organizes `User: <exact addition>` through the existing full-text organizer. This is a typed journal operation, not a voice session or HWMT/profile extraction. The original destination field is retained; results may append to the other text fields or fill empty scalar/rating fields. Existing values, time-correction markers and fields manually changed during the request are preserved. A later typed scalar correction therefore remains in the original text rather than replacing an already populated scalar.

Jobs belong to their recorded owner and stop applying after an authentication-generation change. Results persist before application; applying fields and removing the job share one save. New additions during a request remain queued separately. Provider failures have at most three automatic attempts with increasing delays, then a relevant Retry control. Restart/foreground maintenance resumes eligible jobs while idle; iOS suspension does not guarantee execution. A process loss after the provider responded but before the response was saved can repeat the paid request. A durably saved result is reused without another request. Original-source edits hold the result for review instead of overwriting the edit; automatic resolution of that hold is not implemented.

The local queue and manual field-generation markers are not included in the cloud journal payload. Original and organized journal fields use the existing Supabase writer. Loss of the device can lose unfinished organization state despite the already backed-up journal text. No new table, fake conversation, session receipt or metadata inside the organizer input is introduced. Corrupt queues are retained and shown as needing review; they do not starve other days.

An operator-only DEBUG launch request can enroll one explicitly authorized existing day for the matching signed-in owner. It does not scan history or append the journal again. A local marker commits with enrollment and survives completion to prevent re-enrollment. The owner approved November 11 once; execution on the phone remains pending installation and acceptance. This explicit operator enrollment may complete the approved historical day after its edit window; ordinary typed additions retain the today/yesterday boundary.
