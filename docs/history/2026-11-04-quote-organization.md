# Superseded quote-based organization and recovery

**Document purpose:** Historical reference: preserves the superseded quote-validation organization workflow. It is not current operating guidance; follow root AGENTS.md and the current feature contracts.

Snapshot before the owner removed AI-generated supporting quotes. Reference only; current contract is [Organization recovery](../ORGANIZATION_RECOVERY.md).

# Journal organization recovery

[Architecture](../ARCHITECTURE.md) · [Status](../STATUS.md) · [Verification](../VERIFICATION.md)

## Failure and diagnosis

The previous extractor rejected its entire result if any field lacked a nonempty value/quote, if the quote did not occur exactly in the user transcript, or if a rating was invalid. It saved only a generic error, not the rejected proposal. This explains the all-or-nothing failure mechanism, but cannot establish the precise old rejected quote.

The fresh read-only audit identifies Journal validation for the latest November 4 pending session; two November 3 failures identify no field. Their expected/received fragment counts match. Neither punctuation nor another specific mismatch is established. No failed session was rerun by this repair.

## Current contract

- Validate each requested field independently against its own user-source chunk. Null means legitimately absent; missing/malformed items remain pending. Never normalize/fuzzy-match a quote or use assistant words/context from another chunk as evidence. This preserves provenance checks, not a guarantee of semantic classification correctness.
- Atomically save accepted additions and a private checkpoint per chunk. Failed sections do not discard accepted sections or erase existing text. Finish with one immutable per-session contribution receipt when all fields resolve; do not revise existing receipts.
- Use stable session/chunk/section operation IDs. Retries request only unsettled fields and cannot revise accepted ones. Chronological projection preserves session order, scalar corrections, manual edits and intentional repetitions.
- Keep the original transcript/audio untouched. Private attempt records retain proposal JSON plus section, rule, source/quote/value hashes and quote length in the existing local draft Data field. Human-facing failure text contains only section/rule, a short session ID and accepted-part count; no private quote/value or provider body is logged.
- Known diagnosed failures wait for the existing **Retry saved conversation** action instead of automatically repeating paid extraction on foreground. Reopening restores the failure message. Processing valid parts still requests existing journal/cloud sync; partial processing stays on Talk with the retry visible.
- Existing today/yesterday guards still apply. Expired sessions remain held read-only. One failed session does not block recovery of later sessions. Source changes, corrupt checkpoints or missing partial ledgers stop for review instead of guessing or duplicating.

## Boundaries and remaining checks

No new table/model/schema, hosted write, historical migration, fragment cutover, voice-provider change or staged-turn-path change. Checkpoints reuse `JournalRecordingDraft.proposal`; finalized receipts add optional operation metadata, so older receipts still decode. Original conversation, organized entry and findings remain separate.

Private organization drafts are local-only under the existing backup exclusions. Raw real conversations and committed daily entries use existing approved cloud backup. Restoring a partial session without its ledger safely blocks further append; cross-device checkpoint portability/review tooling is not built here. There is no new website, diagnostic export screen or automatic repair model call.

Synthetic tests verify exact/missing/nonmatching evidence, isolated field/chunk failure, targeted retries, restart recovery, source change, manual data protection, chronological multi-session/scalar behavior and mocked provider parsing. The owner subsequently authorized installation/reprocessing: installed in place after backup; both November 3 failed sessions completed. November 4 Journal remains pending with a retained nonmatching-quote diagnostic; owner retried and the exact-evidence check still fails. Supabase state/text fingerprints verified; Sheets is now intentionally paused by the owner with pending snapshots retained. Physical conversation acceptance is separate. See Status and Verification for installation evidence.
