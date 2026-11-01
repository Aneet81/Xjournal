# Current status and open items

Updated November 1, 2026 after the audit repairs. See the current verification row below; older proof remains dated, not a fresh device acceptance claim. [Requirements](../REQUIREMENTS.md), [Architecture](ARCHITECTURE.md), [Decisions](DECISIONS.md), [Verification](VERIFICATION.md).

## Implemented and last known evidence

| Area | Evidence and limit |
| --- | --- |
| Voice-first two-tab UI, local transcript/audio capture, user-only extraction, atomic append-once | Source present. October 26 record: 57 unit tests and 2 Simulator UI tests passed; synthetic live greeting/extraction checks passed. These are dated evidence, not a fresh full-suite result. |
| Audible live voice and locked audio | Owner confirmed GPT speaks and conversation continues when locked on October 27. Smoothness, echo/barge-in and all audio routes are not comprehensively verified. |
| Lock Screen timer/status/End | Simulator system-panel test passed; owner explicitly confirmed “Panel appears and End works.” Old “physical confirmation pending” notes are superseded. |
| Real journaling activation | October 28: 10 focused conversation tests passed, signed build installed in place. Fresh phone health at 11:06 PM New York: 141 dates, all 128 imported 2025 dates, no local-save failure, zero pending syncs, key/cloud configuration present. This does not prove a newly completed real-talk journal or upload. |
| Sheets one-row-per-date | October 4 live replay/readback proved update/retry behavior and preserved 128 historical placements; 14 mocked server tests and 40-test Xcode suite recorded passed. New live-talk production receipt after real activation remains unverified. |
| Audit repairs | Date guards/held old recovery, periodic live guide checks, bounded all-or-nothing extraction with source links, stale reflection refresh and End/Start serialization implemented. Offline unit/UI regression: 76 passed; final focused run after End/Start repair: 21 passed (overlapping tests, not an additional 21 distinct cases). Zero failures/skips/runtime warnings. Synthetic OpenAI session acknowledged the guide event and closed normally. Signed build/signature verification passed; installed in place on the iPhone. Startup verified after owner opened the phone: fresh health at November 1, 12:32 AM New York (04:32:25Z) reports 143 journal dates, all 128 imported 2025 dates, no local-save failure and zero pending syncs. Key/cloud configuration is present. New conversational behavior still needs owner acceptance; health does not establish a new talk or live Sheet readback. |
| GitHub | Private Aneet81/Xjournal; each completed verified change is to be committed/pushed. No journal data or credentials in repository. |

Earlier dated evidence is retained from prior work/owner confirmations; the audit-repair row identifies newly run checks. Private artifact locations and older counts/test results remain in [History](history/README.md); artifacts may be absent on a fresh clone. The October 27 profile was reported to expire November 3. Signing succeeded for this repair; the current profile expiration was not rechecked. The initial locked-phone launch blocker is resolved: owner opened the app and fresh startup diagnostics were read successfully.

## Open verification and code gaps

1. Complete a real talk → End → confirm dated local fields and matching Sheets row; repeat once to check append without duplicate row. Cross-reference historical dates on phone against the original/Sheet. No claim of fresh end-to-end acceptance yet.
2. Topic drift: the app now sends a private guide check after three user/assistant exchanges, between playback/input, and the silence guide widens rather than always revisiting the last story. Caption deltas/replays are not counted individually. This is periodic steering, not a semantic topic classifier/section tracker; natural behavior and exceptions still need a phone conversation test.
3. Edit boundary repaired: both manual and live apply enforce today/yesterday before mutation, with a second check after extraction. Expired pending talks are marked readOnly and retained locally without API extraction or history edits; they do not starve newer recovery. Already-applied retries remain harmless. There is no UI for overriding the lock or exporting held talks.
4. Reflection: completed-day automatic policy remains. A stale existing completed-day reflection now offers explicit “Refresh · uses OpenAI” inside its disclosure. Pending talks/insufficient words block refresh, old results survive failure, and an in-flight entry change rejects stale output. No automatic paid reruns or current-day manual analysis tab.
5. Provenance improved without schema migration: receipt JSON stores per-section quotes and matching user fragment IDs, including split quotes. Recovered audio is labelled as that source without fabricated fragment links; old receipts still decode. Full heard/unheard assistant playback history and processing-revision records remain unimplemented design details.
6. Long-talk extraction repaired: consecutive chunks up to 3,000 characters, bounded 6,000-character context and 8,000 output tokens per request. All chunks must succeed before the single journal commit; repetitions and per-chunk evidence remain. This costs one extraction request per chunk, not per conversational turn. Failed/refused/incomplete chunks retain the whole talk for retry. Real-recording recovery accuracy (iOS 26 assets), semantic classification and all long-session/interruption cases remain unverified.
7. Raw transcripts/audio remain local with no defined automatic cleanup or device-loss backup. Google journal receipts do not prove raw conversation backup. No end-to-end encryption or Supabase access policies are implemented.
8. Background backup is best effort; exact 23:59 wakeup is never guaranteed. Fresh production server version/configuration and credentials are unverified today; earlier unauthorized/receipt defects were repaired, not current assumed blockers.

## Requested / not implemented

- Supabase: owner supplied project reference and requested MCP setup. CLI server registration succeeded October 31; browser authorization was waiting. Current authentication/tool availability is unverified. No Supabase SDK/schema/auth/RLS/sync/migration exists in the app. No journal data uploaded there by this work.
- Private cloud transcript backup and full-history semantic/contextual memory: destination, retention, retrieval rules and security choices remain undecided. Today's notes are the only live journal context currently supplied.
- Admin feedback/rating/corrections, versioned guide activation/retest/rollback and separate testing workflow: deferred by owner to prioritize real journaling. Feedback does not automatically train model weights.
- Spoken End and “Hey Journal” launch: requested, not implemented. Current End control and Lock Screen End work. Siri/App Shortcuts/Vocal Shortcuts options were discussed, not built.
- No automatic personalization/profile. No weekly/fortnightly/monthly audits or historical analysis workflow.

Update this file when a gap closes with evidence. Move old detailed incidents to History instead of stacking conflicting dated overrides here.

Current repair evidence (ignored local artifacts): `work/LiveVoiceDerivedData/Logs/Test/Test-MirrorJournal-2026.11.01_00-21-24--0400.xcresult` (76 offline tests), `Test-MirrorJournalUnitTests-2026.11.01_00-24-27--0400.xcresult` in the same folder (21 final focused tests), and `work/audit-repair-device-build.log`. Live probe sent eight seconds of synthetic silence, received audio and an instruction acknowledgement, then confirmed close. It does not prove reduced topic looping on a real conversation or a new production Sheet receipt. No schema change, provider switch or raw-conversation cloud upload.
