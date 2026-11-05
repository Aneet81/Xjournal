# Turn capture: staged, not cut over

Owner-approved target: one `daily_conversations` owner/date row containing chronological sessions and original user/GPT turns. Original dialogue stays separate from the organized journal and Health/Wealth/Mood/Time findings. Interrupted assistant text is retained; heard words must not be inferred from received captions.

## Current state

- New path is implemented behind **`JOURNAL_TURN_CAPTURE_STAGE=1`**, off by default. No phone activation/installation or production cutover in this step. Installed production capture, extraction, legacy memory retrieval and fragment uploads remain active. Local reader/restore code now accepts validated v2 daily captions alongside original session metadata; it has not been installed. No historical migration or deletion.
- `ConversationTurnCapture.swift` stores new staged sessions in a private, protected, atomically replaced local outbox. It never imports existing conversations. Stable session/event/turn IDs preserve deliberate repetitions and reject conflicting retries. Caption pieces stay as local staging/recovery evidence; they are not separate rows in the new cloud protocol. Matching acknowledgements retire only their pending envelope; full local caption evidence is retained.
- November 5 live inspection verifies `checkpoint_daily_conversation`, `retain_staged_turn_sessions` and its enabled trigger are installed, and migration `20261104155944` is recorded. The earlier November 4 deployment rejection is historical evidence, not current absence. Do not reapply that migration. The client remains off by default; the new integrity-repair migration is local only.

## Turn and playback limits

[GPT-Live](https://developers.openai.com/api/docs/guides/live-conversations#transcript-deltas) has timestamped caption deltas but no completed-turn event or stable server turn ID. The assembler groups consecutive speaker runs by session audio timing, preserves text/spaces, and keeps stable IDs as late captions split provisional runs. Long pauses alone do not finalize or erase a turn. Overlaps and speaker boundaries are labelled inferred; missing timestamps fall back to receipt sequence/time. This is not proof of complete grammatical utterances.

Every active turn is provisional until the session closes. Player callbacks establish aggregate frames played/queued, not caption-to-word alignment or actual human hearing. Stopping with queued output marks the last assistant turn `output_stopped_with_audio_queued`; abrupt disconnect/crash without that evidence is marked `possible_session_interruption`. All assistant turns remain `heard: unverified`. Server-side barge-in without an explicit client stop cannot be conclusively identified from these caption/audio events. A recovered session records the recovery observation time without inventing an actual stop time. Conflicting/missing caption IDs retain local evidence, flag review, and block the staged upload rather than silently replacing words.

## Save and retry contract

- Each received caption updates the local checkpoint immediately. A 30-second task attempts cloud checkpoints during an active staged talk; End also requests backup independently of AI extraction. Foreground retry runs alongside the existing backup loop. iOS background/network execution is still best effort. Speech not yet transcribed is not magically recoverable from captions; existing microphone audio capture is unchanged.
- An immutable in-flight snapshot is saved before sending. A lost receipt replays that exact snapshot first; later words remain queued. The server deduplicates identical requests and rejects stale revisions. Updates replace only the matching active session in the existing daily row; other sessions retain their payloads and relative order. Closed sessions are immutable.
- The server locks session identity and day, prevents one session appearing under another date, and checks retained event hashes/turn IDs. The local repair inserts an earlier offline session before the first strictly later start, leaving existing payloads/order intact; equal starts follow existing peers. The currently deployed original RPC does not yet include that repair. Automatic cross-device conflict merging is not provided.
- The compatibility trigger prevents legacy fragment refreshes from erasing staged sessions. Original fragment/session/contribution tables are not modified by the new checkpoint RPC. No archive backfill occurs.
- Account binding and existing owner Auth/backup approval are required. The RPC is security invoker and uses existing owner RLS; no secret/client credential change.

## Status for the owner

Normal production currently offers overall Supabase status/Sync now, Sheets status and journal processing errors; it has no per-turn receipt display. “Retry saved conversation” retries organization, not raw dialogue backup.

When staging is enabled, **Settings → Supabase → Conversation saving · staged** lists each turn's speaker/time and `Saved on phone · waiting`, `Synced`, `Saved on phone · sync failed`, or `Not saved · retry`. It includes local-save retry and conversation-backup retry. Source-identity issues show `caption needs review`; stale cloud copies explain that review is needed. A failed local checkpoint is also shown immediately on Talk, with retry when recoverable; a corrupt/stale checkpoint requires review rather than a nonfunctional retry. Staged captions do not appear on Talk; the separately implemented interruption-recovery disclosure can show saved/recovered evidence for review. A conflict editor/backup history/export UI and physical accessibility/usability acceptance still need separate work; no website was added.

## Verification and next gate

App and isolated SQL tests are recorded in [Verification](VERIFICATION.md) and [Status](STATUS.md). They use synthetic data only. PGlite 0.5.15 was downloaded to a temporary test directory; it is not an app dependency. To repeat with a separately installed test runtime:

```sh
PGLITE_MODULE=/absolute/path/to/pglite/dist/index.js node supabase/tests/run_isolated.mjs
```

The harness creates mock Auth roles/claims and applies migrations in an in-memory PostgreSQL engine, then runs all three rollback-only SQL suites. It does not connect to Supabase. This does not test hosted Auth/REST, real parallel database connections, long-session hardware performance, or actual iPhone audio/network suspension.

Before migration/cutover: explicitly approve hosted staging deployment; verify the native SDK/RPC round trip and a disposable staging conversation on the phone; test actual interruptions, locked/offline transitions and disk reopening; review original-versus-turn text/speaker/time and receipts. Only then separately approve historical conversion, reader/restore cutover and stopping new cloud fragment rows. Existing fragment evidence must remain until verification and an explicit retention/deletion decision. Broader memory and startup personal context remain outside this step.

## Activation safeguards and remaining gates

Owner requests verified daily synthesis, default activation and in-place installation. Old-row deletion remains a separate exact-scope confirmation; none has occurred. The earlier Mac responsiveness pause is resolved and the owner resumed this local safety stage. Latest targeted storage check found about 37 GiB available; no source/data/cache deletion was part of this stage. Production/default/device cutover remains pending the gates below.

- Cleanup is local commit `9b70bbe`; no push. Its two existing UI checks have passing iOS 26.5 results in separate runs. The initial journal case exceeded its two-minute allowance; rerun with a five-minute allowance passed. No phone installation.
- Verified frozen phone SQLite snapshot: 390 dates, three findings, 25 total conversations, 4,669 total fragments, 14 receipts; no real capturing marker. All 23 CAF backups match frozen source sizes, have CAF signatures and recorded SHA-256 hashes. Private artifacts: ignored `work/turn-cutover-2026-11-05/phone/`.
- Stable cloud export: 390 journals, three findings, 17 real conversations, 4,412 fragments, 14 receipts and six daily rows. All 4,842 cloud rows restored into a separate in-memory PostgreSQL engine with every row hash unchanged. Before/after export fingerprints match. Private export/restore proof: `/Users/aneetkc/Documents/Codex/2026-11-05/task/private-turn-backup/stable-20261105/`.
- Independent raw-dialogue reconciliation: all 4,412 fragments occur once in 339 turns across 17 sessions/six dates. Parent conversation day keys determine dates; fragment day keys are null. Three recovered-text session payloads are preserved. An offline version-2 synthesis candidate includes exact source proofs and original session metadata; production daily rows remain legacy format.
- Compared 41,068 phone/cloud fields: raw conversation data matches; two structured journal fields (Journal and Things I did wrong) differ. Both versions are retained in their independent backups. Do not overwrite either as part of dialogue conversion; this is not a zero-difference claim for every journal field.
- Current native capture retains exact serialized caption proofs, isolates a failed session, preserves newer pending speech across matching/wrong/lost acknowledgements, and drains a closed snapshot after replay. Ordinary audio-buffer frame updates no longer rewrite the archive; caption/stop events remain immediate durable writes.
- `DailyConversationSource` validates exact proof hashes, full sequence coverage, turn wording/speaker/timing/order and day/session identity. `DailyConversationBridge` uses captions once, rejects differing/extra legacy evidence and holds missing/lagging metadata. Original conversation/receipt rows remain authoritative for mutable organization/recovered-text metadata; daily-only metadata is not invented. Numeric metadata is the existing backup contract; ISO support is limited to daily wrapper/proof dates.
- Reader and missing-only restore can consume metadata plus daily v2 captions without old fragment rows, but uploads still retain originals. Restore now checks local-only identities and rejects duplicate/unknown inputs before writes. No fragment-write transition or default activation occurred.
- Local migration `20261105142541_harden_daily_turn_integrity.sql` reconstructs source proofs, normalizes logical UUID locks, pins session/day identity, preserves old-writer data and supports full replay. All three isolated SQL suites and migration replay/transaction rollback checks pass. This migration is **not deployed**.
- See [current verification](VERIFICATION.md#daily-checkpoint-readerrestore-safety-november-5). Still required: hosted repair/readback/Auth and truly concurrent connections; fresh old-writer catch-up/reconciliation; approved historical conversion; final signed build, fresh phone backup, installation and physical acceptance. The v2 row protects its captions from legacy refresh, but later legacy-only fragments require explicit reconciliation. No old row is eligible for deletion.

Existing AIView/JournalSentencePlacement edits and the separate project-file rewrite remain preserved and excluded from the cleanup commit. The local safety stage is verified separately from production activation. No production data/schema mutation, new default activation, source deletion or GitHub change was made by this activation work.
