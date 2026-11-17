# Conversation capture and session storage

**Document purpose:** Defines current schema-4 session capture, exact revision acknowledgments, cloud representation, and compatibility/rollback boundaries. Despite the stage filename, it is the current session-saving contract, not an instruction to enable an old daily-v2 canary.

## Current local implementation

One stable owner/session row represents each Talk-to-End conversation. `SessionTranscript` schema 4 contains one ordered speaker-labelled `transcript`, plus session ID, revision, pinned journal date, start/end time and state outside it. Optional `recoveryStartUTF8` marks the recovered user tail outside the text. There are no per-turn IDs, timestamps, source proofs or interruption flags inside the transcript. Local caption events remain durable for retry/recovery. The same finalized script is sent to the organizer.

Capture is always enabled for new talks. Settings retains upload pause and existing owner approval; pausing cannot retract a dispatched request. Approval, owner/generation and pause are rechecked immediately before dispatch. Periodic best-effort checkpoints, speaker changes and End update the same row; speaker changes are not completion proof. Final events drain before closure; genuine interruptions remain incomplete. iOS background delivery is not guaranteed.

An immutable pending request keeps its original format for lost-ack replay. Retired legacy requests are excluded after authenticated retirement-ID lookup; the server no longer accepts schema 3. Their local evidence is retained. Receipts must match both session and revision. New cloud writes do not create legacy conversation/fragment rows. Local transcripts are retained after acknowledgment.

## Local checkpoint disk validation

Every persist still reads the actual on-disk outbox before its synchronous atomic write. A RAM-only SHA-256/generation pair records bytes fully decoded on successful opening or successfully encoded/written by this instance. Identical bytes at the same generation skip redundant full-archive decoding; any difference runs the original complete decode and generation comparison. File size, timestamps or generation alone never authorize reuse. The proof advances only after a successful write; unchanged schema, source ordering, upload receipts and corruption/stale-writer holds remain. This is not a cross-process locking guarantee: the original read/check/write race boundary is unchanged. No source is pruned or truncated. Whole-archive encoding and other caption work remain synchronous.

## Historical legacy completion-marker compatibility

The following bridge describes the pre-retirement upgrade. It is not an available production write route after retirement; local decoders/evidence remain for recovery.

An acknowledged daily-v2 closed source can acquire a local completion flag after the full-transcript upgrade. Inspection compares the entire validated source against the recorded acknowledgment, normalizing the absent legacy flag and revision. A finalized recovery suffix at a strictly newer local revision is also excluded from the original-base comparison only when the old source has no recovery suffix; the full suffix remains in the subsequent schema-4 upload. Existing differing remote recovery remains held. Exact matches may automatically clear a compatibility hold; genuine source differences remain held. A retained local legacy acknowledgment supports the existing additive schema-3 bridge before schema 4, including lost-ack replay/relaunch. No old row is deleted or rewritten, and discovery alone never dispatches uploads. The foreground loop rechecks previously failed local caption projections after sync, without repeating organization or transcription. [Evidence and rollout](VERIFICATION.md#automatic-legacy-source-promotion).

## Reading, restoration and organization

Owner-scoped session/date reads return the canonical script. Compatibility readers reconstruct turns from speaker labels and the recovery offset without inventing original caption IDs or timing. Same-phone restoration preserves original events. A plain script cannot reconstruct original event timing and a literal line beginning `User:` or `Assistant:` inside spoken text is inherently ambiguous; exact canonical text is retained. Historical schema-3/daily-v2 local decoders remain; current cloud reads query only retained tables.

New organization is one full request, with a durable result and atomic once-per-session application. The direct session receipt requires the exact closed parent revision; parent locking serializes concurrent source/receipt changes. Acknowledged raw text alone is not organized-journal success. [Organization](ORGANIZATION_RECOVERY.md), [recovery](INTERRUPTION_RECOVERY.md).

## Rollout and rollback

Schema-4-only production functions and the approved retirement are deployed; build 15 is installed and authenticated phone reading passed. Hosted rollback-only checks cover owner isolation, replay, source/receipt linkage and retired-source rejection. New physical Talk acceptance for build 15 remains separate. See [Status](STATUS.md) and [Verification](VERIFICATION.md).

Before installation: [device-update coverage/risk preflight](DEVICE_UPDATE_POLICY.md), idle phone and advance notice; no new phone-to-Mac snapshot. First acceptance must confirm normal End, interrupted/offline/retry, exact cloud text, organization and acknowledgment. Pause uploads if problems arise and preserve outboxes/results. Keep schema-4 readers/functions once schema-4 rows exist; an older binary alone is not a lossless rollback. Before any binary rollback, retain existing data/backups, flag unprotected local work under the device-update policy and test reader compatibility against synthetic versions of those rows; do not create a fresh phone-to-Mac backup. The separately approved legacy retirement is complete. Any further destructive scope requires its own action-time approval; do not downgrade stored scripts.

Production old raw write routes are retired: old tables/RPCs are removed and schema-3 documents rejected. Installed build 15 queries private owner-scoped retirement IDs to prevent old phone copies being re-uploaded. The owner-approved historical raw tests were deleted after a verified backup; journals/findings/current sessions remain. [Retirement evidence](LEGACY_SESSION_RETIREMENT.md). [Prior format and controls](history/2026-11-08-turn_capture_stage.md) are historical only.
