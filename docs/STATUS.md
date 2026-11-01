# Current status and open items

Reviewed against source November 1, 2026; no app code changed or new runtime/device verification performed during this documentation audit. [Requirements](../REQUIREMENTS.md), [Architecture](ARCHITECTURE.md), [Decisions](DECISIONS.md), [Verification](VERIFICATION.md).

## Implemented and last known evidence

| Area | Evidence and limit |
| --- | --- |
| Voice-first two-tab UI, local transcript/audio capture, user-only extraction, atomic append-once | Source present. October 26 record: 57 unit tests and 2 Simulator UI tests passed; synthetic live greeting/extraction checks passed. These are dated evidence, not a fresh full-suite result. |
| Audible live voice and locked audio | Owner confirmed GPT speaks and conversation continues when locked on October 27. Smoothness, echo/barge-in and all audio routes are not comprehensively verified. |
| Lock Screen timer/status/End | Simulator system-panel test passed; owner explicitly confirmed “Panel appears and End works.” Old “physical confirmation pending” notes are superseded. |
| Real journaling activation | October 28: 10 focused conversation tests passed, signed build installed in place. Fresh phone health at 11:06 PM New York: 141 dates, all 128 imported 2025 dates, no local-save failure, zero pending syncs, key/cloud configuration present. This does not prove a newly completed real-talk journal or upload. |
| Sheets one-row-per-date | October 4 live replay/readback proved update/retry behavior and preserved 128 historical placements; 14 mocked server tests and 40-test Xcode suite recorded passed. New live-talk production receipt after real activation remains unverified. |
| GitHub | Private Aneet81/Xjournal; each completed verified change is to be committed/pushed. No journal data or credentials in repository. |

Evidence is recorded from prior work/owner confirmations, not rerun today. Private artifact locations and older counts/test results remain in [History](history/README.md); artifacts may be absent on a fresh clone. The October 27 profile was reported to expire November 3; present signing/account/phone state is unverified, not an assumed blocker.

## Open verification and code gaps

1. Complete a real talk → End → confirm dated local fields and matching Sheets row; repeat once to check append without duplicate row. Cross-reference historical dates on phone against the original/Sheet. No claim of fresh end-to-end acceptance yet.
2. Topic drift: owner reports getting stuck on one story. Guide suggests moving naturally, but silence instructions reinforce the last topic. No enforced follow-up budget, section-coverage tracker or context retrieval exists. Requested behavior remains open.
3. Edit boundary: manual controls and legacy draft apply enforce today/yesterday. `VoiceConversationStore.apply` does **not** check that boundary; delayed recovery can update an older pinned day. Owner policy for old pending talks is unresolved; do not document universal enforcement.
4. Reflection: coordinator processes completed eligible days automatically on foreground. Manual Analyze today UI still exists only as an unmounted legacy view. No reachable explicit refresh after late edits; source timestamp retained. Do not promise current-day manual analysis or automatic revision refresh.
5. Provenance: original fragment/evidence/session receipts exist; no per-field fragment-ID references, processing revision model or full assistant heard/unheard playback record. Those earlier design details are not implemented.
6. Recovery: interrupted audio recovery depends on iOS 26/local speech assets. Real-recording recovery accuracy, long-session extraction limits and network/interruption combinations need acceptance. Live extractor has a 4,000-token output budget and no explicit input-length gate; raw data retention does not prove all detail fits its result.
7. Raw transcripts/audio remain local with no defined automatic cleanup or device-loss backup. Google journal receipts do not prove raw conversation backup. No end-to-end encryption or Supabase access policies are implemented.
8. Background backup is best effort; exact 23:59 wakeup is never guaranteed. Fresh production server version/configuration and credentials are unverified today; earlier unauthorized/receipt defects were repaired, not current assumed blockers.

## Requested / not implemented

- Supabase: owner supplied project reference and requested MCP setup. CLI server registration succeeded October 31; browser authorization was waiting. Current authentication/tool availability is unverified. No Supabase SDK/schema/auth/RLS/sync/migration exists in the app. No journal data uploaded there by this work.
- Private cloud transcript backup and full-history semantic/contextual memory: destination, retention, retrieval rules and security choices remain undecided. Today's notes are the only live journal context currently supplied.
- Admin feedback/rating/corrections, versioned guide activation/retest/rollback and separate testing workflow: deferred by owner to prioritize real journaling. Feedback does not automatically train model weights.
- Spoken End and “Hey Journal” launch: requested, not implemented. Current End control and Lock Screen End work. Siri/App Shortcuts/Vocal Shortcuts options were discussed, not built.
- No automatic personalization/profile. No weekly/fortnightly/monthly audits or historical analysis workflow.

Update this file when a gap closes with evidence. Move old detailed incidents to History instead of stacking conflicting dated overrides here.
