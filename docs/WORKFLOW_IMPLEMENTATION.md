# Workflow ownership implementation

Approved scope: behavior-preserving responsibility/dependency restructuring from main a4b6435 plus documentation 2edce69. No schema, provider, deployment, public enrollment or data-policy changes. Each stage must pass before its dependent stage proceeds.

| Stage | Status | Verification gate |
| --- | --- | --- |
| 1 Baseline | Passed: 106 tests, zero failures (`/tmp/workflow-baseline.xcresult`) | Source inventory and synthetic completion, outbox, typed and owner tests |
| 2 Lifecycle | Passed focused checks; integrated UI/device gates pending | Shared foreground/background construction, idempotent wiring, cancelled/overlapping maintenance |
| 3 Cloud ownership | Focused substeps passed; integrated verification pending | Authority, read-only, checkpoint, snapshot/restore substeps with existing owner/revision tests |
| 4 Completion | Extracted; focused verification running | Exact-source acknowledgment, durable result/reopen and atomic application |
| 5 Workflow connections | Not started | Typed/voice exclusion, consent, profile/HWMT/manual feedback unchanged |
| 6 Boundaries/docs | Not started | Compiler access checks, integrated build and independent review |
| 7 Delivery | Not started | Full isolated regression, reviewed merge, same-identity install and physical acceptance |

## Baseline inventory and invariants

- UI startup: AppRootView creates voice, cloud, profile, typed and consent dependencies; separate tasks wire services, authenticate, import optional Debug data, recover and reflect. Multiple activation paths can overlap.
- Foreground: 30-second sync/HWMT/recovery/profile/checkpoint/typed pass; distinct completed-day loop. Activation recovers then reflects. Background saves current context, cancels connecting (not active listening), and schedules existing refresh.
- Headless: MirrorJournalApp.performNightlyBackup independently builds cloud/voice services, pumps HWMT and syncs. The new runtime must not create competing authority/queue owners within the same process.
- End/interruption: source reconciliation and optional recovered audio, frozen package, exact cloud acknowledgment, durable organizer result, atomic journal/receipt/application marker, then owner-checked backup. Caption capture and recall remain independent.
- Typed additions: save exact text and embedded pending job together; idle/consent/scope gate before attempt; saved result applied with generation/manual edit protections. Voice coordinator currently supplies exclusion/status as well as model dispatch; extracting dispatch alone would be unsafe.
- Cloud: authentication and local-owner binding; distinct profile/memory/diagnostics scopes; approval pause; checkpoint CAS; read-only date/month/topic; journal/profile backup, receipts, missing-only restore; managed HWMT schedule/read handover.
- Preserved boundaries: serial audio executor, Live/recall/delivery policies, storage codecs/ledgers/SwiftData identity, profile/timing evidence, AI consent/metering, Node gateway, scheduled HWMT worker, owner dashboard, release scripts and widget.

## Existing regression evidence reused

FullTranscriptCoordinatorTests covers offline End/ack resume, persistent wait-state reopen, suspended upload, owner changes, durable result and empty completion. ConversationTurnCaptureTests covers one uploader/joiners and revision acknowledgment. TypedJournalOrganizationTests covers original-save-first, consent denial, retries and manual edits. BackupOwnerPrivacyTests covers SDK owner changes, sign-out, restore and delayed acknowledgments. These are the baseline gate, not a replacement for lifecycle tests introduced with stage 2 or final physical acceptance.

New tests must cover real missing boundaries, not duplicate these tests merely under new names. No paid Live/native production tests are included in baseline execution.

Stage 2 evidence: initial 37 tests passed; independent review found preview isolation, failed cold-background Auth retry and background capability gaps. Corrected all three. Follow-up 63 tests passed, then 30 privacy/lifecycle tests including background profile exclusion, and 8 lifecycle tests including shared-waiter cancellation and stale completion. Sources/results: `/tmp/workflow-lifecycle-v2.xcresult`, `-v3.xcresult`, `-v4.xcresult`. Background sync retains its narrower profile/new-receipt/confirmation scope; queued foreground requests retain priority. No phone/service action.

Stage 3 partial evidence: account authority extraction passes 32 owner/privacy and Live renewal tests (`/tmp/workflow-account.xcresult`); reader extraction passes 58 owner/date/topic tests (`/tmp/workflow-reader.xcresult`); checkpoint transport extraction passes 92 owner/outbox/completion tests (`/tmp/workflow-checkpoints.xcresult`). Independent source review of account/reader found no blocking regression. SDK access remains internal, not an exclusive Auth capability boundary; authenticated reads can invalidate expired authority. No schema, SDK or hosted changes.

Stage 3 snapshot evidence: 28 owner/deletion tests and 6 snapshot contract tests pass. Review caught transient reporting state surviving account invalidation; reset added without touching receipts, with a regression. Final owner/snapshot pass: 31 tests (`/tmp/workflow-snapshot-reset.xcresult`). Snapshot selection/receipt encoding/restore application now belong to CloudSnapshotStore; façade retains UI-level operation serialization and feedback.
