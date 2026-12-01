# Full-transcript implementation

**Document purpose:** Records the implementation and original rollout of the full-transcript replacement. Current organization and capture contracts live in Organization Recovery and Turn Capture; old build numbers and checklists here are historical evidence.

Historical implementation status: production functions were deployed and build 10 installed; scoped normal-End/interruption acceptance was subsequently recorded in Verification. Current source and installed-build status belong to Status. Branch: `feature/full-transcript-organization`.

## Approved contract

One session package holds the complete ordered speaker-labelled transcript, with session ID, revision, journal day and session times outside the text. The same finalized text goes to Supabase and the organizer. No caption/turn IDs, timing or source metadata inside the organizer input. Local source records remain for durability. Upload receipts must identify session and revision; retries must not duplicate sessions or journal contributions.

Normal End uses live captions only. Interruption/capture failure transcribes recorded microphone audio and appends its unchanged text once, without a heading, fuzzy matching, merging or semantic deduplication. Preserve repeats inside a result. Initial transcription plus two retries; after both retries fail audio becomes cleanup-eligible, independently of organization/upload failure. Cleanup runs every two days when execution permits, not after a two-day minimum age. Delete only eligible audio. Retain transcripts, journal and minimal retry/failure records. Successful audio is done only after organized-result cloud confirmation for the correct session/version is durably saved locally.

Organizer: one `gpt-6-luna` Responses request, full transcript (at least 100,000 characters tested), owner-supplied field instructions plus explicit organize-only/no rewriting rule. Direct field JSON, strings except numeric/null rating; structure/type checks only, no sentence-ID or quote validation. Keep journal narrative complete even when details repeat in highlight fields. Keep destination day internal. Do not change HWMT/profile behavior unnecessarily.

## Dependency checklist

- [x] Inspect branch/dirty state/storage; create dedicated branch. Restored six pre-existing deleted files with explicit owner approval; deletion patch retained privately at `/tmp/xjournal-preexisting-deletions-20261108.patch`. Untracked `docs/DOT_CODEX_GUIDE.md` remains unrelated.
- [x] Shared versioned transcript package + durable local pending state. Verify exact text, repeat preservation, revisions, restart.
- [x] Conditional recovery and append-once operation. Verify differing/overlapping text, interrupted attempts, already-held sources, two retries.
- [x] Supabase package RPC/receipt and readers/restore. Verify owner isolation, stale writes, lost acknowledgments, old/new compatibility.
- [x] Full-request organizer and exact agreed instructions. Verify complete >100k text, one request, JSON types, no hidden truncation/metadata.
- [x] Atomic session organization result/application and cloud confirmation. Verify earlier/manual journal preservation, retries and restart without duplicates.
- [x] Audio lifecycle/cleanup schedule. Verify successful result acknowledgments and exhausted transcription retry eligibility; no text deletion.
- [x] Integrated offline/native SQL/SDK regression; remove only proven-unused code after replacement tests pass.
- [x] Commit/push and review completed; source integrated through the resolved PR stack. Current follow-up review gates remain separate.
- [x] Original production rollout and build-10 installation completed with scoped physical acceptance; broader acceptance is not implied. Historical backup steps do not override the current device-update policy.

## Verification boundaries

The initial local stage made no production mutations, phone actions or paid calls; subsequent real-model and rollout evidence is recorded in Verification. Prior existing compiled recovery tests establish the old behavior only, not this replacement. Record actual test outcomes here as stages finish. Old schemas/readers still needed by historical data are not unused solely because new writers change.

## Current evidence and boundaries

- Schema 4 keeps one exact script and the owner-approved recovery offset outside it. It preserves old pending request formats for lost-ack replay before promotion, and retains legacy readers and local evidence. New ended sources require exact raw acknowledgment before organization.
- The owner’s full prompt and organize-only clarification go to `gpt-6-luna` with one script. Greater-than-100,000-character Unicode input is tested through mocked actual URLSession requests. No paid provider call: availability is owner-confirmed; actual fidelity, provider limits, latency and cost are unmeasured. One full request avoids repeated chunk instructions but may use more context/output tokens; no spending cap was added.
- Initial microphone transcription plus two failed retries; no mismatch-review gate for new/adopted sessions. Existing recovered candidates append unchanged once. Durable provider fields survive application retry. Only the correct joint journal/receipt cloud acknowledgment or exhausted transcription failures makes managed audio eligible on the two-day cleanup cadence. Transcripts/results remain.
- Legacy local closed sessions can be adopted. Unknown organization, missing old partial progress and manually edited partial results remain explicit holds; historical source and choice models are deliberately retained. The unused old chunk request/extract transport is removed. Nothing in production or on the phone was deleted.
- Final offline run: **500 XCTest + 11 Swift Testing pass**. Three actual isolated Auth/PostgREST/Swift SDK cases pass, covering End/relaunch receipts, paused raw → organization → journal/receipt confirmation/restore, and many captions/two sessions/offline/retrieval without legacy raw rows. Four selected simulator UI cases pass (the pause case rerun after stale label assertions were corrected). Ten isolated SQL suites pass. Native PostgreSQL races exercise both source-first and receipt-first lock order. Detailed artifacts and earlier failures are in [Verification](VERIFICATION.md).
- Numeric/null rating is retained, including fractional values, in local/cloud data and journal display. Manual controls/calendar colors retain the existing integer scale. At this original stage Sheets was paused with an integer-only contract. PR #29 subsequently retired the client integration; do not update or resume that retired sender.
- A text-only script cannot recover original event timing. Literal speaker-label lines inside spoken text are ambiguous for compatibility parsing; exact canonical text stays intact. Recovery microphone text may repeat captions or contain echo. Local result/retry ledgers are not fully cloud-backed. Legacy-only sources colliding with existing cloud revisions stay held rather than overwriting them.
- The owner approved `20261108190259_full_transcript_session_packages.sql`; hosted deployment/tests, fresh backup/idle checks and advance-notice build 10 installation passed. Physical acceptance remains. Preserve schema-4 support after any schema-4 row exists; do not use an older binary as an assumed lossless rollback. One authorized synthetic real-model test, hosted rollback verification and protected build 10 installation have now passed; new-build physical voice acceptance remains pending.
