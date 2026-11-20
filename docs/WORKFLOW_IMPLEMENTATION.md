# Workflow ownership implementation

**Document purpose:** Records the stages, verification, and delivery gates for the PR #30 workflow-ownership restructuring. It is a specific implementation record, not the general development/release procedure or an instruction to repeat completed stages.

Approved scope: behavior-preserving responsibility/dependency restructuring from main a4b6435 plus documentation 2edce69. No schema, provider, deployment, public enrollment or data-policy changes. Each stage must pass before its dependent stage proceeds.

| Stage | Status | Verification gate |
| --- | --- | --- |
| 1 Baseline | Passed: 106 tests, zero failures (`/tmp/workflow-baseline.xcresult`) | Source inventory and synthetic completion, outbox, typed and owner tests |
| 2 Lifecycle | Focused and integrated unit/UI checks passed; physical gates separate | Shared foreground/background construction, idempotent wiring, cancelled/overlapping maintenance |
| 3 Cloud ownership | Focused substeps and integrated unit/UI checks passed | Authority, read-only, checkpoint, snapshot/restore substeps with existing owner/revision tests |
| 4 Completion | Passed 32 focused tests | Exact-source acknowledgment, durable result/reopen and atomic application |
| 5 Workflow connections | Passed focused and targeted synthetic UI checks | Typed/voice exclusion, consent, profile/HWMT/manual feedback unchanged |
| 6 Boundaries/docs | Integrated unit/UI checks, independent review and Release artifact check passed | Compiler access checks, integrated build and independent review |
| 7 Delivery | PR #30 merged as `41cf382`; build 43 preparation recorded; install/phone acceptance not established | Full isolated regression, reviewed merge, same-identity install and physical acceptance |

The tests below record the source and conditions used during restructuring and subsequent recovery work. See [Status](STATUS.md#current-delivery-baseline) for current merge, installation and acceptance status.

The following inventory describes responsibilities before extraction and the invariants to preserve; it is not the resulting ownership map. Use [Architecture](ARCHITECTURE.md#workflow-ownership-after-restructuring) for current ownership.

## Baseline inventory and invariants

- UI startup: AppRootView creates voice, cloud, profile, typed and consent dependencies; separate tasks wire services, authenticate, import optional Debug data, recover and reflect. Multiple activation paths can overlap.
- Foreground: 30-second sync/HWMT/recovery/profile/checkpoint/typed pass; distinct completed-day loop. Activation recovers then reflects. Background saves current context, cancels connecting (not active listening), and schedules existing refresh.
- Headless: MirrorJournalApp.performNightlyBackup independently builds cloud/voice services, pumps HWMT and syncs. The new runtime must not create competing authority/queue owners within the same process.
- End/interruption: source reconciliation and optional recovered audio, frozen package, exact cloud acknowledgment, durable organizer result, atomic journal/receipt/application marker, then owner-checked backup. Caption capture and recall remain independent.
- Typed additions: save exact text and embedded pending job together; idle/consent/scope gate before attempt; saved result applied with generation/manual edit protections. Voice coordinator currently supplies exclusion/status as well as model dispatch; extracting dispatch alone would be unsafe.
- Cloud: authentication and local-owner binding; distinct profile/memory/diagnostics scopes; approval pause; checkpoint CAS; read-only date/month/topic; journal/profile backup, receipts, missing-only restore; managed HWMT schedule/read handover.
- Preserved boundaries: serial audio executor, Live/recall/delivery policies, storage codecs/ledgers/SwiftData identity, profile/timing evidence, AI consent/metering, Node gateway, scheduled HWMT worker, owner dashboard, release scripts and widget.

## Existing regression evidence reused

FullTranscriptCoordinatorTests (declared in FullTranscriptOrganizerTests.swift) covers offline End/ack resume, persistent wait-state reopen, suspended upload, owner changes, durable result and empty completion. ConversationTurnCaptureTests covers one uploader/joiners and revision acknowledgment. TypedJournalOrganizationTests covers original-save-first, consent denial, retries and manual edits. BackupOwnerPrivacyTests covers SDK owner changes, sign-out, restore and delayed acknowledgments. These are the baseline gate, not a replacement for lifecycle tests introduced with stage 2 or final physical acceptance.

New tests must cover real missing boundaries, not duplicate these tests merely under new names. No paid Live/native production tests are included in baseline execution.

Stage 2 evidence: initial 37 tests passed; independent review found preview isolation, failed cold-background Auth retry and background capability gaps. Corrected all three. Follow-up 63 tests passed, then 30 privacy/lifecycle tests including background profile exclusion, and 8 lifecycle tests including shared-waiter cancellation and stale completion. Sources/results: `/tmp/workflow-lifecycle-v2.xcresult`, `-v3.xcresult`, `-v4.xcresult`. Background sync retains its narrower profile/new-receipt/confirmation scope; queued foreground requests retain priority. No phone/service action.

Stage 3 partial evidence: account authority extraction passes 32 owner/privacy and Live renewal tests (`/tmp/workflow-account.xcresult`); reader extraction passes 58 owner/date/topic tests (`/tmp/workflow-reader.xcresult`); checkpoint transport extraction passes 92 owner/outbox/completion tests (`/tmp/workflow-checkpoints.xcresult`). Independent source review of account/reader found no blocking regression. SDK access remains internal, not an exclusive Auth capability boundary; authenticated reads can invalidate expired authority. No schema, SDK or hosted changes.

Stage 3 snapshot evidence: 28 owner/deletion tests and 6 snapshot contract tests pass. Review caught transient reporting state surviving account invalidation; reset added without touching receipts, with a regression. Final owner/snapshot pass: 31 tests (`/tmp/workflow-snapshot-reset.xcresult`). Snapshot selection/receipt encoding/restore application now belong to CloudSnapshotStore; façade retains UI-level operation serialization and feedback.

Stage 4 evidence: `/tmp/workflow-completion.xcresult`, 32 completion/recovery tests pass. Workflow phases preserve source freeze, exact acknowledgment, saved-result reuse and atomic journal application. Independent source review found no blocking regression.

Stage 5 evidence: `/tmp/workflow-typed-v2.xcresult`, 36 typed/completion/admission tests pass. The first attempt was stopped because unit-host preview bypassed an injected organizer and its test waited indefinitely; default-only preview and a bounded test wait correct the harness. This was not a physical-device hang. Shared admission is observable by voice; the view now uses runtime queue wiring. No new voice prompt/model behavior.

Stage 6: cloud wire types moved to CloudRecordContracts with façade aliases for existing callers/tests. Internal implementation state remains private and MainActor-isolated; no new package or broad abstraction. Architecture/Decisions/Status describe implemented responsibilities and unchanged external boundaries. Full offline unit and targeted synthetic UI verification plus final independent source review pass; see evidence below.

Integrated offline verification: `/tmp/workflow-integrated.xcresult` passes 684 XCTest + 11 Swift Testing tests, zero failures and no compiler warnings. Paid VoiceLiveIntegrationTests, NativeSupabaseIntegrationTests and the private-archive opt-in test were excluded, not passed. Final independent source review found no additional confirmed code regression; its lifecycle wording concern is corrected. Helper tests do not establish a complete cold-background → foreground runtime acceptance case; that remains a separate limitation. All four targeted synthetic UI checks pass (`/tmp/workflow-ui.xcresult`): typed yesterday organization/rating, consent persistence/withdrawal, history/cloud Settings, and paused checkpoint visibility across relaunch.

Delivery candidate: PR [#30](https://github.com/Aneet81/Xjournal/pull/30), runtime `85dc863715484b59c6e7ba43bb5b6a2d24d5f428`. Signed Debug build 43 passes existing app/extension identity, strict/deep signature, paired-device profile and effective public backend configuration checks. `/tmp/workflow-build43-proof.json` records binary hashes and installed=false. Profiles currently expire November 17/18 UTC; recheck at install. The Release-only resource checker rejects Debug preview dylibs by design; no private archive is present. Separate unsigned Release compilation passes (`/tmp/workflow-release43.log`); the unchanged release-artifact privacy check passes with 13 approved files. This is not a signed distribution archive or TestFlight acceptance. Phone discovery reports paired but disconnected; current Talk/sync/hold state is unknown. At that candidate-preparation stage, no merge, deployment, install or phone-data copy had occurred. PR #30 was subsequently merged; installation is not established here.

Historical pre-merge check: GitHub reported PR #30 mergeable; Supabase Preview is skipped, not a passing hosted integration check. Local tests and independent source review support review readiness, not merge approval or phone acceptance.

## Post-merge safety audit

PR #30 merged as `41cf382` on November 16 with owner authorization; installation is still pending. The owner subsequently requested completing necessary earlier safety checks. A missing integrated persistent-reopen case was added: saved organizer result before application is reused without another provider request; a second reopen after application retains exactly one contribution and unchanged journal text. Together with existing frozen-source, pending-ack reopen, failed confirmation and owner-scope cases, 27 focused tests pass in `/tmp/workflow-crash-gap-v2.xcresult`. These simulate durable boundary interruption with new containers/outbox/ledger instances; they do not force-kill a physical process at every disk-write instruction or prove all disk-full conditions. No runtime, schema, service or installed app change.

Independent test review corrected the simulated state to persisted pending before result saving, exercised recoverPending on reopen, and prohibited provider dispatch in every phase. Corrected 27-test run passes. Earlier objects remain alive during store reopening; physical termination remains unverified.

### Actual runtime background → foreground check

PR #31 now adds a Debug dependency-injection initializer for JournalAppRuntime. Normal construction is unchanged. The injected path uses real bootstrap/background/foreground recovery while suppressing unrelated operator imports, optional archive import, probes, key setup and scheduling. Temporary profile/consent/source/ledger/SwiftData stores and an isolated Supabase SDK HTTP fixture are used.

`/tmp/runtime-handoff-v3.xcresult`: 53 owner/lifecycle/completion tests pass, zero failures. The runtime test starts with a fresh signed-out backup component and an existing SDK session, authenticates during background startup, retains pending result/source without checkpoint upload, then acknowledges and applies on foreground. Repeated foreground activation keeps one receipt and exact synthetic journal text, with zero organizer calls. Independent review findings on isolation, cold account construction and state expectations are resolved; no remaining scoped blocker found.

The initial unsuccessful test reached the optional Debug archive importer; its content-bearing log/result are private, excluded from Git, and are not synthetic evidence. The corrected seam explicitly suppresses that path. This verifies application orchestration, not OS scheduling, process termination, unavailable Keychain, token refresh, hosted services or a complete repeated maintenance interval. Installation remains pending; build43 predates this test-seam change and needs rebuilding if this head is installed.

### Termination and credential-failure automation

The paused-checkpoint UI test now removes the seed flag before launching a second process. `/tmp/termination-pending.xcresult` passes: checkpoint/recovery-caption counts and paused state survive XCUIApplication termination/relaunch. This verifies retained pending state, not arbitrary mid-write crashes or exact transcript-byte comparison.

An isolated SDK credential-store test throws OSStatus -25308 while access is unavailable. It verifies no journal/checkpoint dispatch, preserved unsynced note and approval, and same-owner access after a fresh client reads the restored store. Independent review identified an unsynchronized failure switch; it is now protected by the storage lock. This simulates Keychain failure, not actual device lock or same-client recovery. Final related regression run passes 53 tests (`/tmp/credential-termination-regressions.xcresult`), including runtime handoff and durable-result reopen cases.

Combined physical acceptance plan after final reviewed build/signing preflight: one normal Talk with a date lookup and a later new day detail; lock/unlock while talking, End and confirm the later detail is organized; then background/reopen and confirm pending/saved state remains and no duplicate appears. Inspect technical acknowledgment/recovery state. OS-scheduled background launch is a separate observation controlled by iOS; a debug-triggered execution cannot prove scheduling. No uninstall or phone-data export. Ask for phone readiness only when installation is ready.

### Owner-requested demo recording identification

Owner approved deleting nine old demo recordings, but count/date-only deletion was rejected by automatic approval review because it did not establish file identity. No recordings were deleted. The destructive implementation was removed before delivery. A Debug launch-only inventory now exports allowlisted recording IDs, filenames, timestamps, phase/management flags and organization revisions to Caches/recording-inventory.json; no audio, transcript or recovery words are serialized. It suppresses foreground/background maintenance during inventory and removes stale output before an export attempt. Eight recovery/inventory tests pass in /tmp/inventory-tests.xcresult; inventory-only device build45 is being prepared. Exact selection and deletion remain separate from this read-only inventory.

Owner declined metadata copying. The export/runtime trigger is removed. A Debug on-phone review sheet lists exact IDs, filenames and dates; only an explicit on-phone delete action removes that displayed selection. It validates identity/date/filename equality, unique and unshared filenames, path/file types and inactive recovery before removal. Journals/transcripts/cloud rows are untouched. Independent review removed an unrelated general-cleanup call and added active-transcription rejection; deletion feedback only refreshes local presentation. This replaces the inventory-export approach; no report was copied and no audio has yet been deleted by the agent.

Individual demo-recording rows now provide an explicit trailing swipe Delete action (full-swipe disabled). Exact selected-item safeguards are unchanged; remaining rows survive and the sheet can reopen after partial cleanup. Ten synthetic lifecycle/deletion tests pass in /tmp/swipe-audio-delete.xcresult, including preservation of an unselected file and ledger record. Independent review found no destructive-safety regression; its remaining-warning issue is corrected by recomputing metadata only, without invoking cleanup. Physical swipe interaction remains pending.
