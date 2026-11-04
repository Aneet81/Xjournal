# Turn capture: staged, not cut over

Owner-approved target: one `daily_conversations` owner/date row containing chronological sessions and original user/GPT turns. Original dialogue stays separate from the organized journal and Health/Wealth/Mood/Time findings. Interrupted assistant text is retained; heard words must not be inferred from received captions.

## Current state

- New path is implemented behind **`JOURNAL_TURN_CAPTURE_STAGE=1`**, off by default. No phone activation/installation or production cutover in this step. Existing capture, extraction, memory retrieval and fragment uploads remain active. No historical migration or deletion.
- `ConversationTurnCapture.swift` stores new staged sessions in a private, protected, atomically replaced local outbox. It never imports existing conversations. Stable session/event/turn IDs preserve deliberate repetitions and reject conflicting retries. Caption pieces stay as local staging/recovery evidence; they are not separate rows in the new cloud protocol. No cleanup is performed yet.
- `checkpoint_daily_conversation` and the compatibility trigger are **pending SQL, not deployed**. Automatic approval review rejected the production deployment as outside the staged/test-first scope. Do not run `db push` or apply this migration without explicit owner approval.

## Turn and playback limits

[GPT-Live](https://developers.openai.com/api/docs/guides/live-conversations#transcript-deltas) has timestamped caption deltas but no completed-turn event or stable server turn ID. The assembler groups consecutive speaker runs by session audio timing, preserves text/spaces, and keeps stable IDs as late captions split provisional runs. Long pauses alone do not finalize or erase a turn. Overlaps and speaker boundaries are labelled inferred; missing timestamps fall back to receipt sequence/time. This is not proof of complete grammatical utterances.

Every active turn is provisional until the session closes. Player callbacks establish aggregate frames played/queued, not caption-to-word alignment or actual human hearing. Stopping with queued output marks the last assistant turn `output_stopped_with_audio_queued`; abrupt disconnect/crash without that evidence is marked `possible_session_interruption`. All assistant turns remain `heard: unverified`. Server-side barge-in without an explicit client stop cannot be conclusively identified from these caption/audio events. A recovered session records the recovery observation time without inventing an actual stop time. Conflicting/missing caption IDs retain local evidence, flag review, and block the staged upload rather than silently replacing words.

## Save and retry contract

- Each received caption updates the local checkpoint immediately. A five-second task attempts cloud checkpoints during an active staged talk; End also requests backup independently of AI extraction. Foreground retry runs alongside the existing backup loop. iOS background/network execution is still best effort. Speech not yet transcribed is not magically recoverable from captions; existing microphone audio capture is unchanged.
- An immutable in-flight snapshot is saved before sending. A lost receipt replays that exact snapshot first; later words remain queued. The server deduplicates identical requests and rejects stale revisions. Updates replace only the matching active session in the existing daily row; earlier sessions keep their positions/content. Closed sessions are immutable.
- The server locks session identity and day, prevents one session appearing under another date, and checks retained event hashes/turn IDs. An older offline session arriving after a newer session is rejected for review, not inserted by rearranging existing sessions. Automatic cross-device conflict merging is not provided.
- The compatibility trigger prevents legacy fragment refreshes from erasing staged sessions. Original fragment/session/contribution tables are not modified by the new checkpoint RPC. No archive backfill occurs.
- Account binding and existing owner Auth/backup approval are required. The RPC is security invoker and uses existing owner RLS; no secret/client credential change.

## Status for the owner

Normal production currently offers overall Supabase status/Sync now, Sheets status and journal processing errors; it has no per-turn receipt display. “Retry saved conversation” retries organization, not raw dialogue backup.

When staging is enabled, **Settings → Supabase → Conversation saving · staged** lists each turn's speaker/time and `Saved on phone · waiting`, `Synced`, `Saved on phone · sync failed`, or `Not saved · retry`. It includes local-save retry and conversation-backup retry. Source-identity issues show `caption needs review`; stale cloud copies explain that review is needed. A failed local checkpoint is also shown immediately on Talk, with retry when recoverable; a corrupt/stale checkpoint requires review rather than a nonfunctional retry. No transcript appears on Talk. A conflict editor/backup history/export UI and physical accessibility/usability acceptance still need separate work; no website was added.

## Verification and next gate

App and isolated SQL tests are recorded in [Verification](VERIFICATION.md) and [Status](STATUS.md). They use synthetic data only. PGlite 0.5.15 was downloaded to a temporary test directory; it is not an app dependency. To repeat with a separately installed test runtime:

```sh
PGLITE_MODULE=/absolute/path/to/pglite/dist/index.js node supabase/tests/run_isolated.mjs
```

The harness creates mock Auth roles/claims and applies migrations in an in-memory PostgreSQL engine, then runs all three rollback-only SQL suites. It does not connect to Supabase. This does not test hosted Auth/REST, real parallel database connections, long-session hardware performance, or actual iPhone audio/network suspension.

Before migration/cutover: explicitly approve hosted staging deployment; verify the native SDK/RPC round trip and a disposable staging conversation on the phone; test actual interruptions, locked/offline transitions and disk reopening; review original-versus-turn text/speaker/time and receipts. Only then separately approve historical conversion, reader/restore cutover and stopping new cloud fragment rows. Existing fragment evidence must remain until verification and an explicit retention/deletion decision. Broader memory and startup personal context remain outside this step.
