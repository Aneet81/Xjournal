# Conversation capture and session storage

## Current local implementation

One stable owner/session row represents each Talk-to-End conversation. `SessionTranscript` schema 4 contains one ordered speaker-labelled `transcript`, plus session ID, revision, pinned journal date, start/end time and state outside it. Optional `recoveryStartUTF8` marks the recovered user tail outside the text. There are no per-turn IDs, timestamps, source proofs or interruption flags inside the transcript. Local caption events remain durable for retry/recovery. The same finalized script is sent to the organizer.

Capture is always enabled for new talks. Settings retains upload pause and existing owner approval; pausing cannot retract a dispatched request. Approval, owner/generation and pause are rechecked immediately before dispatch. Periodic best-effort checkpoints, speaker changes and End update the same row; speaker changes are not completion proof. Final events drain before closure; genuine interruptions remain incomplete. iOS background delivery is not guaranteed.

An immutable pending request keeps its original format for lost-ack replay. Old schema-3 requests are acknowledged before a closed source advances to schema 4. Receipts must match both session and revision. New cloud writes do not create legacy conversation/fragment rows. Local transcripts are retained after acknowledgment.

## Automatic legacy completion-marker compatibility

An acknowledged daily-v2 closed source can acquire a local completion flag after the full-transcript upgrade. Inspection compares the entire validated source against the recorded acknowledgment, normalizing the absent legacy flag and revision. A finalized recovery suffix at a strictly newer local revision is also excluded from the original-base comparison only when the old source has no recovery suffix; the full suffix remains in the subsequent schema-4 upload. Existing differing remote recovery remains held. Exact matches may automatically clear a compatibility hold; genuine source differences remain held. A retained local legacy acknowledgment supports the existing additive schema-3 bridge before schema 4, including lost-ack replay/relaunch. No old row is deleted or rewritten, and discovery alone never dispatches uploads. The foreground loop rechecks previously failed local caption projections after sync, without repeating organization or transcription. [Evidence and rollout](VERIFICATION.md#automatic-legacy-source-promotion).

## Reading, restoration and organization

Owner-scoped session/date reads return the canonical script. Compatibility readers reconstruct turns from speaker labels and the recovery offset without inventing original caption IDs or timing. Same-phone restoration preserves original events. A plain script cannot reconstruct original event timing and a literal line beginning `User:` or `Assistant:` inside spoken text is inherently ambiguous; exact canonical text is retained. Historical schema-3/daily-v2 readers remain.

New organization is one full request, with a durable result and atomic once-per-session application. The direct session receipt requires the exact closed parent revision; parent locking serializes concurrent source/receipt changes. Acknowledged raw text alone is not organized-journal success. [Organization](ORGANIZATION_RECOVERY.md), [recovery](INTERRUPTION_RECOVERY.md).

## Rollout and rollback

Schema 4 functions are deployed and build 10 is installed; physical acceptance and first launch remain pending. See [Status](STATUS.md). The new migration updates validation, checkpoint functions and receipt protection without rewriting/deleting history. Review/deploy it before installing this client. Verify hosted owner/anonymous isolation, same-revision replay and source/receipt contention with synthetic rollback checks, comparing existing data fingerprints.

Before installation: current verified accessible-container backup, idle phone and advance notice. First acceptance must confirm normal End, interrupted/offline/retry, exact cloud text, organization and acknowledgment. Pause uploads if problems arise and preserve outboxes/results. Keep schema-4 readers/functions once schema-4 rows exist; an older binary alone is not a lossless rollback. Before any binary rollback, preserve a fresh full backup and test readers against those rows. No downgrade rewrite or table removal is authorized.

Production old external binaries are not globally cut off yet. The retirement candidate removes old RPC/table routes and rejects schema-3 documents; it queries a private owner-scoped retired-ID list to prevent old phone copies being re-uploaded. Retained legacy history and FK dependencies require the separate [retirement plan](LEGACY_SESSION_RETIREMENT.md); no production archival/deletion occurred. [Prior format and controls](history/2026-11-08-turn_capture_stage.md) are historical only.
