# Daily checkpoint safety stage

**Document purpose:** Preserves the daily-v2 checkpoint safety-stage investigation and its tests before compact schema-4 sessions replaced that cloud route. Use Turn Capture for current saving behavior; the defaults, rollout steps, and remaining work here describe that earlier stage.

Goal: reuse the staged local-first outbox/RPC and make validated daily captions readable/restorable before cutover. Existing immediate SwiftData captions remain active; staged capture stays off by default.

Approach: keep exact immutable in-flight requests, acknowledge only matching revisions, retain newer local speech and isolate failed sessions. Avoid per-audio-buffer archive rewrites. Validate daily source proofs, expand them once per covered session, retain original conversation/receipt metadata and reject differing legacy evidence. Reader tables remain separate from writer tables. Missing metadata is an explicit hold.

Scope: native capture/reader/restore code and tests, existing SQL repair/tests. No new table, provider or dependency. No SwiftData schema change. No live mutation, install, default switch, historical rewrite or source deletion. Preserve recovery commit 01c0c65 and unrelated edits.

Acceptance: durable local captions; 30-second/End best-effort sync; frozen lost-ack replay; independent sessions; exact ordering, speaker and timestamp preservation; no duplicate mixed-source speech; missing/conflicting evidence blocks restore; non-uploadable local records cannot be overwritten; SQL identity locks and replay/rollback hold.

Verification: focused native and isolated SQL tests, migration rerun/rollback. Real hosted Auth/concurrent connections, reader/device acceptance and legacy-only catch-up remain deployment gates. Old fragments and conversation metadata remain intact.

Historical scope: the original body records its named source stage. Later schema-4 capture, approved legacy cloud retirement, profile-decision backup, and PR #30 ownership changes supersede relevant defaults and pending-work claims. Consult [current architecture](ARCHITECTURE.md) and [delivery status](STATUS.md#current-delivery-baseline) before acting; this record does not authorize old migrations, backup copies, or repeated work.

## Seven-improvement checkpoint

| Area | Existing/result of this stage | Remaining |
| --- | --- | --- |
| Grounded recall | Existing single-day lookup/cache/readback now accepts validated daily caption evidence | Selective recent/multi-day recall, optional hybrid search |
| Daily saving | Local outbox, exact proofs, retry/receipt isolation, 30-second/End cadence and reader/restore bridge tested | Hosted repair/Auth/concurrent clients, old-writer catch-up, historical conversion/default activation |
| Local recovery | Commit 01c0c65 retained; restored-no-audio fallback is explicit and nonempty | Phone interruption/background/acoustic acceptance |
| Live delegation | Existing GPT-Live client delegation retained | Only verified further gaps; no rebuild in this stage |
| Correctable profile | Existing source-linked journal/receipt evidence retained | Editable evidence-linked profile and incremental updates |
| Cost controls | Existing duration, bounded extraction and reflection policy retained | Durable usage/cost measurement, budgets and measured text-model evaluation |
| Security/privacy | Owner RLS/Auth, Keychain and exact source guards retained; no credential changes | Hosted acceptance/security review and production credential strategy |

No seven-area completion claim, model switch, paid upgrade or recurring service was introduced. Next implementation stage requires coordinated review.

## Review regressions and repairs

The review of add562f reproduced a durable-stage/SwiftData rollback omission: only the second caption remained available to organization after the first derived insert rolled back. In that simulator run the remaining caption kept sequence 1; a counter-renumber incident was not claimed. Retained staged pieces now materialize missing local fragments and the counter in one save before later captions, End, pending recovery and organization. Existing source differences or already-organized gaps are held; they are never silently renumbered/replaced. Per-session failures stay visible even after another session succeeds. Tests exercise actual organization/receipt creation and exact restore/replay after failure, retry and disk reopening.

End while a checkpoint upload was suspended also reproduced a missed final drain. The serialized uploader now remembers End and sends its closed snapshot after the pending receipt; a lost receipt still replays the original frozen request after relaunch.

SQL/native mismatch baselines accepted negative times, adjacent same-speaker turn splits, missing required native fields and a numeric piece ID. The local repair now rejects them. SQL ordering uses native Double comparison, including a reproduced high-precision tie case. Six exact SQL-accepted/read-back fixtures are bundled into native tests and checked by the isolated harness. Missing audio times remain nil with nonblocking inferred-order warnings. Malformed dialogue fails retrieval visibly; direct source fallback retains unrelated journal fields.

A deterministic restore test also confirms a pre-existing timezone gate: an absolute New York midnight can be the prior day in Los Angeles, while the legacy upload envelope recomputes day_key using the current calendar. Original dates remain untouched. The subsequent local day-identity repair adds a nullable local pin, preserves explicit keys plus exact timestamps, and passes NY/LA/UTC repeat restore/re-upload. Physical upgrade/zone acceptance remains required; historical timestamps are never normalized. A subsequent native gate passes real local parallel connections and Auth/REST; hosted Auth/REST/Swift SDK and physical interruption behavior remain unverified. See the [native gate](VERIFICATION.md#real-local-auth-rest-and-concurrent-postgresql-gate). No production deployment or deletion.

## Civil-day identity and newly closed sessions

Follow-up baselines reproduced LA conversation envelope drift/journal restore rejection, UTC timestamp normalization followed by replay conflict, and a newly closed B omitted from A's initial upload worklist. The local repair preserves DailyEntry.dayKey and its original absolute date separately. Conversation.journalDayKey is nullable/local-only: new captures pin their start-calendar day; restore uses the validated envelope; old nil values resolve from strong pin/receipt evidence or one unique exact-date journal entry. Unknown/conflicting evidence stays held with a visible warning; linked records remain local while independent uploads proceed. ConversationBackup JSON is unchanged.

Organization, edit windows, reflection eligibility, history selection and display use civil keys/display anchors, without rewriting stored dates. Restore validates every envelope before deduplicating even identical payload replay. Synthetic pre-pin schema migration/reopen preserves all seeded source values. This is not a physical-phone migration or a bulk historical pin backfill.

The serialized uploader dynamically discovers newly closed sessions during waits. Failed sessions are bounded per pass and keep frozen requests; a newly closed B proceeds even when A loses its receipt. No timer, parallel uploader or old-data deletion is required for that case.

The staged rollback repair remains conditional on staged capture. The currently off-by-default legacy path still lacks exact-caption replay after a failed SwiftData save; audio recovery is a separate imperfect fallback. Do not claim active production capture has the staged durability until safe cutover.

## Actual SDK integration and reviewed repair

The current gate passes 176 tests, including real local Auth/Swift SDK coordinator receipts/reopening, exact owner REST readback, full native fixtures restored with/without original fragments, and narrow date review despite unrelated journal conflicts. Four SQL suites include the new explicit closed-source reconciliation path; previous proof bytes and all original rows remain unchanged. This API is used by guarded engineering recovery, not automatic app/outbox mutation. Hosted/phone acceptance and cutoff/catch-up remain separate gates. [Current evidence](VERIFICATION.md#sdk-source-reconciliation-and-narrow-day-recovery-november-5).

Phone-side server-repair discovery and explicit recovery are now implemented locally for pending and fully acknowledged closed checkpoints. Original source/retry facts remain intact; stale uploads are quarantined and accepted copies use a separate validated effective lineage. Projection respects existing journal/recovered-source choices. The latest gate is 196 tests with no failures/skips; hosted/device acceptance remains separate. [Recovery contract](SERVER_CHECKPOINT_RECOVERY.md).
