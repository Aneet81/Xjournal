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
