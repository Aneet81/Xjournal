# Verification and operating notes

Read [Status](STATUS.md) before repeating tests or treating an old incident as active. Read [Architecture](ARCHITECTURE.md) to target the changed feature. Compilation, simulated tests, installation, phone behavior and cloud receipt are distinct proof levels.

## Focused checks

- Documentation-only: check local Markdown links, archive preservation, changed-file scope and `git diff --check`; no app rebuild needed.
- `MirrorJournalUnitTests` is the unit-only scheme. Run relevant tests first (for voice: `VoiceConversationTests`; cloud/date/import/migration have dedicated files in `MirrorJournalTests/`). Do not repeatedly rebuild working features without a new concern.
- `MirrorJournal` also includes Simulator UI tests in `MirrorJournalUITests/`: synthetic isolated store via `JOURNAL_UI_TEST_ID`, no normal journal mutation or real cloud configuration. The Live Activity preview test checks the actual system panel and app End handler, not merely stale-card dismissal.
- `MirrorJournal-LiveAI` is opt-in paid testing; inspect its current test source/scheme and provision a simulator Keychain key first. Use synthetic content, never send private archives as test fixtures. A key being stored is not proof it is valid.

```sh
xcodebuild test -project MirrorJournal.xcodeproj -scheme MirrorJournalUnitTests \
  -destination 'platform=iOS Simulator,id=<available-simulator-id>' \
  -only-testing:MirrorJournalTests/VoiceConversationTests
node --test GoogleAppsScript/JournalSync.test.cjs
python3 scripts/verify_archive.py <original.docx> <private-archive.json>
```

Archive verification compares dates/cells without printing journal text. Keep source documents, generated archive, screenshots with personal data, logs and result bundles under ignored private locations.

## Acceptance for behavior changes

- Voice: physical microphone → speech → several seconds pause → speech/interrupt → audible response → End → local journal. Check preserved text, optional missing fields and scalar/rating placement. Hardware probes/mocked transport/Server greeting alone cannot prove the whole flow.
- Repeat/retry: second talk appends; same event/job retry does not duplicate; failed extraction retains pending conversation/audio; relaunch recovers. Check pinned date around midnight and unresolved old-recovery edit boundary.
- Storage: original on-disk schema upgrade, reopen, retain text/ratings/import versions. Database opening/save failure must be retryable without resetting data or claiming success.
- Calendar/manual: rate/change/clear, relaunch, inspect colors, read old dates inline, today/yesterday editable only, future disabled, manual hidden by default. Historical blank date must not create a record.
- Cloud: compare the exact current dated local snapshot with the actual Sheet; repeat update with a new revision and retry the old submission. Exactly one row/date, matching fields/receipt, edits during upload still pending. See [server procedure](../GoogleAppsScript/README.md).
- Lock Screen: start while unlocked, connect, lock, hear continuing talk, see public panel/timer, tap End and confirm actual session stops. Audio route quality requires physical checks.
- Reflection: minimum words, imported-only exclusions, pending-session gating, once/completed-day, source revision, failures retain journals. Extraction has no once/day lockout.

## Installation and recovery

Use only root Xcode project. Before schema changes, privately back up the app's store/WAL and recoverable audio, verify backup completeness, then install in place. Never uninstall/reset as a repair. Development profiles for app and widget can expire; inspect current signing/account state before requesting trust or sign-in. Unlock is needed for launch/test actions when iOS blocks them.

Inspect diagnostics without exposing personal text: Debug health reports show store counts/save/configuration state; live diagnostics show audio frames/routes/queued playback. No keys/transcripts in logs. Health counts/zero pending do not prove a newly completed conversation or current Sheet contents.

If a failure concerns `MirrorJournalUITests-Runner` and missing XCTest, distinguish test-runner launch from app launch. Run tests through Xcode Product → Test or xcodebuild, and open Journal Voice for ordinary use. Earlier runner crash did not establish an app crash.

Keep dated outcomes and proof limits in [Status](STATUS.md), detailed superseded investigations in [History](history/README.md). For a failed deployment, report what is built versus installed and verified; preserve the previous data and revert only the focused change when appropriate.

## Supabase acceptance (November 2)

- 25 focused unit tests passed (backup round-trip/conflict/zero/raw text/both speakers/four-pillar DTO; historical import; voice audit; Sheets payload). Result: ignored `work/SupabaseDerivedData/Logs/Test/Test-MirrorJournalUnitTests-2026.11.02_10-24-16--0500.xcresult`.
- Initial UI check found a real settings navigation failure. Explicit `JournalSettingsRoute` + bound navigation path fixed it. Final two UI flows passed in `Test-MirrorJournal-2026.11.02_10-32-19--0500.xcresult`: Supabase sign-in/import gate and existing voice/settings return. No initial-upload button while signed out; no modal workflow. Auth SDK initial-session warning removed by explicit configuration.
- Five Python document-extraction tests and 16 mocked Apps Script tests passed. Prior verified historical data remains separate from Supabase upload acceptance.
- Live database synthetic tests in `supabase/tests/owner_isolation.sql` passed after all three migrations, then rolled back every fixture. Pre-enrollment security advisor: zero findings; latest post-enrollment Auth check flags disabled leaked-password protection (email-link/code flow is used), see [security notes](SUPABASE.md); three unused-index informational notices on empty tables are expected. No real user records imported.
- Final in-flight edit status safeguard passed the four Supabase unit tests again in `Test-MirrorJournalUnitTests-2026.11.02_10-39-40--0500.xcresult`; new changes remain visibly waiting rather than falsely acknowledged.
- Fresh private pre-install store/WAL backup: SQLite quick_check OK, 386 dates. Existing local model schema unchanged. Owner confirmed Auth sign-in and preview-approved real upload. Full live readback verified 998 records / 10,302 fields with zero errors against the fresh phone store: 386 journal dates, two findings, two real conversations, 606 fragments, two receipts. String/null/zero/identity/parent checks are exact; metadata numeric timestamps allow one microsecond. New talk and separate-device restoration acceptance remain pending. Private proof: `work/supabase/cloud-verification.json`.

See [Supabase operating instructions](SUPABASE.md) for configuration/migrations and exact user steps. All screenshots, database exports, credentials and test results stay ignored.

## Single-day memory (November 3)

- `SingleDayMemoryTests`, `VoiceAuditRepairTests`, `VoiceConversationTests`, `SupabaseBackupTests`: 35 tests passed in `work/SupabaseDerivedData/Logs/Test/Test-MirrorJournalUnitTests-2026.11.03_10-53-19--0500.xcresult`. Final nine memory tests passed after clearing/blocking cache on sign-in transitions, in `Test-MirrorJournalUnitTests-2026.11.03_11-00-00--0500.xcresult` (overlapping, not nine additional distinct tests).
- Covered local/DST dates, missing years and spoken dates, ambiguous ranges, every source/transcript page, cache/refresh, year clarification before first delegation, retries, sign-out/stale-request guards, fragmented captions, exact quote rejection, full long-source coverage and pinned-date extraction instructions.
- Synthetic Live PCM input generated an input caption, a client delegation, accepted day-memory thinking context, grounded assistant audio and confirmed close. Separate synthetic backend checks use actual quote-selector source and reject unknown IDs/quotes. Low-rating speech explicitly left an unrecorded reason unknown. No private diary data was sent as a paid test fixture; private probe logs stay ignored.
- Device signing initially failed with No Accounts; owner re-authenticated, final build/signature passed and installed in place. Fresh private 387-date store/WAL backup passed SQLite integrity check. Opt-in phone reader succeeded for November 1 using existing owner authentication: all five sources, 387 records, zero reported coverage issues. The database revision fingerprint matched before/after, confirming no historical changes. Private proof: `work/day-memory/phone-read-proof.json`. Actual spoken multi-turn owner acceptance remains pending in [Status](STATUS.md).
- Read-only implementation: `SupabaseBackup.readDayMemory` only SELECTs through existing Auth/RLS. No migrations, policies, writes or SwiftData fallback added. `DayMemoryProbe` is DEBUG-only, opt-in and reports counts/coverage only.

Repeated-date repair verification: owner reported that only the first dated request worked and year prompts repeated. Final 33 focused memory/audit/conversation tests passed in `work/SupabaseDerivedData/Logs/Test/Test-MirrorJournalUnitTests-2026.11.03_11-21-40--0500.xcresult`. New cases cover repeated switches, contextual year/correction, clarification before a later delegation, late/out-of-order captions, overlapping backchannels and a six-second user pause. Synthetic Live test used the production resolver/controller/caption assembler/guide with fictional records: three different dates (including omitted-year inheritance and an explicit year change), then a cached last-day follow-up; four delegations and four grounded spoken replies passed. This does not replace the earlier real authenticated five-source phone read proof or physical speech acceptance. Initial probe harness incorrectly waited for audio-frame silence (Live sends continuous audio); corrected it to wait on spoken caption progress. Signed final build/signature passed and the repair was installed in place and launched successfully after a private pre-install store backup passed integrity with 388 dates. Private probe/logs: `work/day-memory-repair/`.

## GPT-only full-section readback (November 3)

- Native-reader draft was explicitly reverted before phone installation; see [decision history](history/2026-11-03-system-reader-reverted.md). No `AVSpeechSynthesizer`, system reader, microphone masking or UI/audio replacement remains in app source.
- 33 existing memory/audit/conversation regressions passed in the 37-case GPT-only run. One new full-context equality test exposed nondeterministic JSON key ordering; sorted-key encoding fixed it. Final four readback tests passed in `work/SupabaseDerivedData/Logs/Test/Test-MirrorJournalUnitTests-2026.11.03_23-41-27--0500.xcresult`. They cover every character of long field/context transport, requested section/focus/negation, For tomorrow as a section, empty/0, cache/no quote-call behavior, discussion/date switching and sign-out. Retired native-speech test counts are not current GPT proof.
- Synthetic Live speech (fictional journal, no private archive): client delegation, all full-field context pieces accepted, audio returned, all 204 original words present contiguously/in order in output captions, confirmed close. Same `gpt-live-1`/`meridian`; no quote-selection request. The model added a short closing phrase after the whole original. This proves that sample, not guaranteed wording for all generative audio. Private fixture/log: `work/day-memory-readback/gpt-live-probe.log`.
- Final four routing tests passed in `work/SupabaseDerivedData/Logs/Test/Test-MirrorJournalUnitTests-2026.11.03_23-43-35--0500.xcresult`, including general Journal reading versus pronoun-based section focus. Signed GPT-only device build passes. Current physical installation/acceptance is recorded in [Status](STATUS.md). The exact-reading branch uses `session.instructions.append`; normal answers continue through commentary. No database/schema/auth change. No complete phone hardware or arbitrary-length spoken-fidelity claim.

November 4 installation: verified the signed GPT-only bundle and absence of system-reader symbols, then installed in place and launched on the connected iPhone. Fresh private pre-install store/WAL backup passed `quick_check`, 388 dates. Startup health (`2026-11-04T11:39:43Z`) confirms 388 dates, all 128 imported 2025 dates, no local-save failure, zero pending Sheets syncs, and preserved key/cloud configuration. Private proof: `work/day-memory-readback/installed-health.json`. Owner spoken reading/section switching remains unverified; installation and health are not speech acceptance or fresh Sheet contents.

November 4 sync diagnosis (read-only): private phone snapshot passed integrity. Three pending November 3 real talks have 658/579/250 fragments; all 1,487 sequence/speaker/text fingerprints exactly match Supabase, including both speakers. Extraction evidence validation failed before daily-entry application. November 3’s structured fields are empty locally and in Supabase, and Google Sheet Journal row 384 matches the local empty entry. Zero pending Sheets syncs was therefore insufficient evidence of completed talk finalization. Two November 2 sessions are held under the existing read-only date rule and also have complete cloud fragment sequences. All five active Supabase tables still have RLS and owner-gated policies. No code, records or schema were changed. No model rerun or Sheet write was performed. Offending generated section/quote remains unknown because failed proposals were not retained. Private proof files: `work/sync-audit-2026-11-04/`.

## Daily append and dialogue records (November 4)

- 45 focused Simulator tests passed (conversation, audit recovery, Supabase snapshots, date memory and full GPT readback). New cases cover reversed processing order, one daily row, same-session replay, deliberate repeated statements, manual edits/clears, and complete speaker turns with late captions. After the final legacy-scalar correction, all 13 targeted conversation tests passed again; these overlap the 45-case run.
- Both live SQL suites passed with synthetic users/records rolled back: `owner_isolation.sql` and `daily_conversations.sql`. A test exposed identical-payload retries accepting mismatched identity metadata; the second migration rejects that mismatch. Source immutability, session/day identity, batch rollback, owner/nonowner/anonymous access and partial/completed coverage passed. Concurrent multi-device scheduling was not load-tested; transactions use owner serialization and existing revision conflicts, not automatic device merging.
- Backfill produced four owner/date dialogue records containing eight sessions. Every one of 3,172 source pieces appeared exactly once, and each assembled turn matched the concatenation of its referenced original pieces. The original source fingerprint was unchanged before/after deployment and synthetic tests. No historical extraction was rerun, original source table rewritten, or Sheet altered. Files contain only synthetic fixtures, schema and code.
- Deployed migrations are reconciled to hosted versions `20261104133456` and `20261104134338`. Security advisor has no new database warnings; the existing leaked-password-protection Auth warning remains, under the email-link setup documented in SUPABASE.md. All functions added here use invoker rights and the new table has owner RLS.
- Private logs/results: `work/daily-append-final-tests.log`, `work/daily-append-legacy-tests.log`, `work/daily-append-device-build.log`; no proof artifacts are committed. Device backup/installation status is maintained in Status. Real multiple-session phone acceptance is separate from mocked/Simulator tests and live database contract tests.
