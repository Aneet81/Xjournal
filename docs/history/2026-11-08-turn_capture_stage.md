**Document purpose:** Historical reference: preserves the older compact schema-3 capture contract and activation controls. It is not current operating guidance; follow root AGENTS.md and the current feature contracts.

Historical contract before the full-transcript replacement; not current instructions.

# Conversation capture and session storage

Current owner target: one `session_conversations` owner/session row per Talk-to-End conversation. The daily organized journal remains separate. This supersedes the previous owner/day raw-dialogue design; [archived daily-v2 engineering notes](history/daily-v2-rollout.md) describe compatibility, not the new wire format.

## Current state

- The local session build uses compact schema 3: stable session/turn IDs, original assembled text and speaker, pinned day/timezone, timing where known, revision, capture status and playback uncertainty. No caption `sourcePieces`, `sourceHashes`, per-word event list or audio is sent in this document.
- Existing `ConversationTurnCapture` retains its schema-2 exact caption outbox on the phone. It persists before projection, freezes requests for retry, acknowledges only matching revisions and retains newer speech. A cloud encoding adapter produces compact sessions; it does not change the original local proofs.
- New raw snapshots no longer send `conversations` metadata rows or `transcript_fragments` rows. Journal/findings/contribution snapshots remain separate. The initial owner preview includes compact sessions so approval is possible before organization creates the first journal entry.
- A 30-second best-effort timer, actual speaker changes and End request checkpoints. Speaker changes never prove completion. Signals during an upload are coalesced into another serial request. The existing close/drain and recovery workflow remains; iOS suspension/network loss can defer delivery.
- New capture defaults on in this build, respecting saved disable/pause choices and existing owner approval. The reviewed production session migration is now verified installed and client grants are narrowed. The direct session receipt repair is verified in production with hosted rollback SQL checks; signed build 5 is installed, capture enabled and uploads unpaused. Two prior daily-v2 acknowledged sources remain intact; no new Talk was started by the agent. Authenticated physical read acceptance passes, while a new-session write/organization/offline acceptance test remains. [Current evidence/blockers](STATUS.md#session-storage-rollout).

## Compact cloud and restore contract

The new security-invoker RPC serializes one logical owner/session, validates document shape and immutable identity, and applies expected-revision checks. Identical lost-acknowledgement replay returns the same revision. Closed rows are immutable; anonymous/nonowner access and client DELETE are disallowed. The server trusts the phone’s validated assembly when newer captions regroup provisional turns; it no longer holds word-to-event proofs or independently proves that old wording survived a regrouping. Exact local sources and CAS/retry tests provide that continuity.

Read by session ID uses the session primary key; date retrieval uses the owner/day index. Reading/restore adapts cloud turns into explicitly derived local `restored-turn` identities, not fabricated original caption IDs. A matching same-phone restore keeps its original event pieces and recovery projection; differing evidence remains a conflict. A blank restore recovers assembled text, speakers, timing and capture status, not the original caption boundaries or local-only unfinished recovery decisions. The new `session_contributions` receipt references the closed compact session and journal directly. Upload waits for a durable schema-3 acknowledgement, while journal-only backup can proceed during a paused/pending raw upload. The new table is normalized only for local consumers; the backup receipt cache retains its server identity. Equivalent legacy/new receipts deduplicate; differing copies or orphan new receipts remain conflicts. A complete contribution receipt restores organization completion; an open session stays visibly provisional. The organizer continues consuming only user speech projected from retained local source or restored turns.

Routine sync does not redownload every immutable acknowledged schema-3 transcript. Explicit inspection/restore can re-read it; old daily-v2 sources retain their discovery path. A single unreadable session is held independently and cannot block another session’s upload. A compact changed server copy is not assigned invented local proofs; it requires review/restore. The archived detailed server-copy acceptance workflow applies only to exact-proof daily-v2 copies.

## Rollout and rollback

The session and direct receipt migrations are deployed; build 5 is installed with capture enabled and uploads unpaused. Physical authenticated reads and foreground backup cycles passed; a newly observed physical Talk/End, offline and interruption test remain distinct acceptance gates. No historical conversion or deletion is required. The read-only cloud inventory and reversible retirement proposal are in [Legacy retirement](LEGACY_SESSION_RETIREMENT.md).

Pause uploads or disable new capture to stop new session requests without deleting the outbox. Disabling capture keeps new talks local; it does not resume cloud fragment uploads. Retain the additive backend schema during rollback. Older binaries may resume their old fragment writer if launched; do not claim a global server-enforced cutoff. Preserve a fresh phone backup and all session rows before any binary rollback; never drop a populated session table as cleanup.

## Controls and recovery

Settings → Supabase → Conversation saving uses **Use session checkpoint capture for new talks** and **Pause session checkpoint uploads**. Saved choices survive restart; the current default is enabled/unpaused when no saved choice overrides it. Disabling capture pauses uploads and keeps subsequent talks local; it does not restart cloud fragment uploads. Existing outboxes, source pieces, frozen requests and receipts remain visible/recoverable. Controls reject unsafe mode changes while capture or sync is active; pause cannot retract a dispatched request. Global backup approval, owner/generation and pause are rechecked after asynchronous authentication, immediately before dispatch.

One session ID identifies a Talk-to-End record; a turn ID identifies an assembled run within that record. New turn IDs are opaque UUID-based identities, independent of provider caption IDs; existing IDs are retained to preserve evidence links. Provider caption identities/proofs remain local. Received captions do not prove complete sentences or heard assistant audio: speaker boundaries/overlaps are provisional, missing timing stays unknown and hearing remains unverified. End drains final events; interrupted restarts stay explicitly incomplete.

## Activation safeguards and remaining gates

The installed compact path stops new legacy raw uploads on this client. Other old binaries are **not** globally blocked by the server yet. Reads/restore still support retained legacy tables and daily-v2 sources, so deleting or simply removing those public tables would break compatibility queries. The [retirement proposal](LEGACY_SESSION_RETIREMENT.md) requires a separate reviewed production decision, verified recovery and old-writer cutoff; no archival or deletion has occurred.

Synthetic local Swift SDK/Auth/REST tests cover compact checkpoint/End, organization receipts, offline restart, replay and restoration. Full offline regressions and isolated SQL evidence are in [Verification](VERIFICATION.md#compact-session-transition-november-7). These are not a new real-phone Talk test. Local recovery, partial organization, profile and outbox state are not all backed up by compact cloud rows; preserve a full phone snapshot before installation or rollback.
