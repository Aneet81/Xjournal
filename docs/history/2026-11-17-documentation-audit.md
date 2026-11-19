# Documentation purpose and staleness audit

**Document purpose:** Records this documentation-only inventory, the merged source used for reconciliation, verified stale claims, and remaining evidence limits. It is an audit record, not another architecture map or release checklist.

## Baseline and scope

GitHub main `41cf38221b9fd23845ef67814414b4f03e31a717` was verified on November 17, 2026; PR #30 merged November 16. All **67 Markdown files tracked in that baseline** are accounted for below, including root guides, feature contracts, release drafts, gateway documentation, and historical snapshots. This audit adds this file and the PR checklist template, bringing the branch inventory to 69 Markdown documents. Untracked/ignored private documents, dependency caches, and other worktrees are not repository documentation and were not edited.

At the original audit PR #31 at `70807c3` was open; base refresh now includes its merge `05246a5` and recovery follow-up. PR #32 now integrates `docs/USER_PROMPT_GUIDE.md` with its purpose header and existing AGENTS guidance. Its merge remains pending until authorized delivery completes. The original 67-file inventory below remains the audit baseline; base-refresh validation now covers 71 files.

## Confirmed stale claims and disposition

| Finding | Evidence | Action |
| --- | --- | --- |
| PR #30 still described as unmerged | GitHub merge state and main SHA | Corrected Architecture, Status, implementation tracker, and verification context; original pre-merge results remain historical. |
| AppRootView still described as lifecycle/service owner | `MirrorJournalApp` owns `JournalAppRuntime`; AppRootView forwards bootstrap/foreground/background events | Corrected current flow and ownership map; labelled the implementation tracker's inventory as pre-extraction. |
| Cloud ownership still presented as one component | `SupabaseAccountSession`, `CloudJournalReader`, `CloudCheckpointSync`, `CloudSnapshotStore` and façade in main | Updated current cloud responsibility descriptions. |
| Sheets paths still described as active or paused | PR #29 retirement and absence of active sender/tools | Corrected current Requirements, Supabase, consent, batching, and verification instructions; retained historical Sheets evidence. |
| Release preparation described as awaiting integration | `.github/workflows/prepare-release-candidate.yml` and required artifact/manifest files exist in main | Marked integrated, manual-only; successful hosted execution remains unverified. |
| One-time November 11 typed enrollment described as pending | Existing Status records build-30 execution, cloud revision 3 and preserved original Journal hash | Replaced pending instruction with historical completion reference; no re-enrollment. |
| Current sampling/readback description mixed with superseded approaches | PersonalProfileStore, SingleDayMemory, VoiceRecallCoordinator and current Architecture/Day Memory sections | Distinguished profile-review snapshots, current Talk sampling/initial input, local journal reads, cloud fallback, and current commentary delivery. |
| Old source-choice links and current backup rules conflict | Archived source-choice section; current DEVICE_UPDATE_POLICY | Fixed active link and operating preflight; historical backup evidence remains unchanged. |
| Reflection model described as gpt-5-mini | HWMTRequest.model and OpenAIClient using it | Corrected active architecture description; historical model evidence stays dated. |
| Historical reviews sound like current inventories | Latest Build Review, Seven Improvements, checkpoint-stage records | Added explicit purpose and historical-scope statements with current pointers; no invented current pass. |

## Evidence limits and follow-up

This is a documentation/source reconciliation, not a fresh app, hosted-service, security, or physical-phone verification. Existing test counts and deployment/install records retain their original scope; source presence never establishes deployment. No external settings, credentials, personal content, or device data were inspected or changed. Current local release-checkout state, hosted gateway/consent/readiness activation, App Store declarations and physical acceptance remain unverified here.

Long historical Status and Verification sections retain original incident chronology and obsolete-at-the-time statements. Their bodies were not rewritten as current facts, and this audit does not freshly reproduce or certify every old claim. Living operating guidance and current-state assertions were reconciled where source/GitHub or already-recorded evidence supports a correction. Read historical sections as evidence for their named source/build, not as new work instructions.

The source shows account binding and cloud/share gates, but AppRootView still presents the local journal while signed out. Architecture now states that limitation accurately; it is not a new local-lock implementation. Product intent must be resolved separately before changing that behavior.

Requirements still requests a persistent new-capture disable choice, while VoiceJournalCoordinator.start re-enables capture for saved Talks and Settings retains upload pause only. The mismatch is recorded in Status; the requirement is preserved pending an owner decision.

Independent review is still required before declaring this broad documentation reconciliation ready to merge. No merge, service deployment, installation, or architectural implementation is authorized by this record.

## Complete file inventory

| Document | Purpose | Disposition |
| --- | --- | --- |
| [AGENTS.md](../../AGENTS.md) | Defines mandatory repository instructions, privacy constraints, approval gates, and which documents the coding agent must consult. | Purpose header added; existing body retained |
| [ENGINEERING_PRINCIPLES.md](../../ENGINEERING_PRINCIPLES.md) | Defines the engineering judgment and responsibility expected of the coding agent. | Purpose header added; existing body retained |
| [README.md](../../README.md) | Introduces SELF TALK and explains how to open and orient yourself in the project. | Purpose header and scope/current-state wording reconciled |
| [REQUIREMENTS.md](../../REQUIREMENTS.md) | Defines the intended product behavior and owner constraints, including approved changes to earlier requirements. | Purpose header and scope/current-state wording reconciled |
| [docs/AI_SHARING_CONSENT.md](../AI_SHARING_CONSENT.md) | Explains phone and scheduled-backend AI-sharing permission, withdrawal, and their safety boundaries. | Purpose header and scope/current-state wording reconciled |
| [docs/AI_USAGE.md](../AI_USAGE.md) | Explains the local AI-usage ledger, recorded counters, Settings presentation, and accounting limits. | Purpose header added; existing body retained |
| [docs/APP_STORE_PRIVACY.md](../APP_STORE_PRIVACY.md) | Records the privacy-manifest audit and draft App Store data disclosures, with unresolved provider and SDK evidence. | Purpose header and scope/current-state wording reconciled |
| [docs/ARCHITECTURE.md](../ARCHITECTURE.md) | Explains how the application currently works: responsibilities, dependencies, data flow, storage, and service boundaries. | Purpose header and scope/current-state wording reconciled |
| [docs/ARCHITECTURE_FOLLOW_UP.md](../ARCHITECTURE_FOLLOW_UP.md) | Tracks what remains to investigate, improve, or decide after the architectural audit. | Purpose header and scope/current-state wording reconciled |
| [docs/CHECKPOINT_SAFETY_STAGE.md](../CHECKPOINT_SAFETY_STAGE.md) | Preserves the daily-v2 checkpoint safety-stage investigation and its tests before compact schema-4 sessions replaced that cloud route. | Purpose header and scope/current-state wording reconciled |
| [docs/CONFLICTS.md](../CONFLICTS.md) | Records how conflicting documentation was reconciled during the November 1 consolidation and subsequent repairs. | Purpose header added; existing body retained |
| [docs/DAY_MEMORY.md](../DAY_MEMORY.md) | Explains current day, month, and topic recall, startup context, source attribution, and request cancellation. | Purpose header and scope/current-state wording reconciled |
| [docs/DECISIONS.md](../DECISIONS.md) | Explains why important owner and engineering choices were made and which choices replaced earlier ones. | Purpose header and scope/current-state wording reconciled |
| [docs/DEVELOPMENT_RELEASE_WORKFLOW.md](../DEVELOPMENT_RELEASE_WORKFLOW.md) | Defines the operating procedure for developing, reviewing, preparing, and releasing changes. | Purpose header and scope/current-state wording reconciled |
| [docs/DEVICE_UPDATE_POLICY.md](../DEVICE_UPDATE_POLICY.md) | Defines the current safeguards for installation, updates, and rollback, including the prohibition on routine phone-to-Mac snapshots. | Purpose header and scope/current-state wording reconciled |
| [docs/DIAGNOSTICS.md](../DIAGNOSTICS.md) | Defines the private technical-log contract, retention, controls, and procedure for a requested log inspection. | Purpose header added; existing body retained |
| [docs/ENTRY_DELETION.md](../ENTRY_DELETION.md) | Records observed deletion, restoration, sign-out, and uninstall boundaries, plus an unimplemented deletion proposal. | Purpose header and scope/current-state wording reconciled |
| [docs/EXPORT_COMPLIANCE_DRAFT.md](../EXPORT_COMPLIANCE_DRAFT.md) | Records a source-specific encryption inventory and draft export-questionnaire guidance. | Purpose header added; existing body retained |
| [docs/FULL_TRANSCRIPT_IMPLEMENTATION.md](../FULL_TRANSCRIPT_IMPLEMENTATION.md) | Records the implementation and original rollout of the full-transcript replacement. | Purpose header and scope/current-state wording reconciled |
| [docs/GATEWAY_CONSENT_INTEGRATION.md](../GATEWAY_CONSENT_INTEGRATION.md) | Records how gateway and AI-consent changes were combined and tested, including resolved races and integration provenance. | Purpose header and scope/current-state wording reconciled |
| [docs/HANG_INVESTIGATION.md](../HANG_INVESTIGATION.md) | Records evidence, diagnoses, fixes, and limits for specific responsiveness incidents. | Purpose header added; existing body retained |
| [docs/HWMT_BACKEND.md](../HWMT_BACKEND.md) | Explains the scheduled backend HWMT worker, tables, ownership handover, and deployment/pause procedure. | Purpose header added; existing body retained |
| [docs/HWMT_BATCHING.md](../HWMT_BATCHING.md) | Explains retained local HWMT batching, source eligibility, result persistence, and capacity limits. | Purpose header and scope/current-state wording reconciled |
| [docs/INTERRUPTION_RECOVERY.md](../INTERRUPTION_RECOVERY.md) | Explains current interrupted-capture transcription, append-once recovery, retry persistence, and conditional audio cleanup. | Purpose header added; existing body retained |
| [docs/JOURNAL_READING.md](../JOURNAL_READING.md) | Defines the authenticated native day/session reading response, source attribution, bounds, and consistency limits. | Purpose header added; existing body retained |
| [docs/LATEST_BUILD_REVIEW.md](../LATEST_BUILD_REVIEW.md) | Preserves the November 7 build review, fixes, and priority assessment at that source baseline. | Purpose header and scope/current-state wording reconciled |
| [docs/LEGACY_SESSION_RETIREMENT.md](../LEGACY_SESSION_RETIREMENT.md) | Records the approved legacy cloud-session retirement, retained relationships, and exact rollout evidence. | Purpose header added; existing body retained |
| [docs/LOCAL_RELEASE_CHECKOUT.md](../LOCAL_RELEASE_CHECKOUT.md) | Explains the guarded source-only release checkout, sync helper, launcher, and recorded installation evidence. | Purpose header added; existing body retained |
| [docs/MANUAL_RELEASE_PREPARATION.md](../MANUAL_RELEASE_PREPARATION.md) | Explains the manual GitHub Actions candidate-preparation workflow, its unsigned checks, and operating limits. | Purpose header and scope/current-state wording reconciled |
| [docs/OPENAI_CREDENTIAL_CHECKPOINT.md](../OPENAI_CREDENTIAL_CHECKPOINT.md) | Explains authenticated server routing for AI, Debug/Release credential policy, authorization controls, and remaining hosting dependencies. | Purpose header and scope/current-state wording reconciled |
| [docs/ORGANIZATION_RECOVERY.md](../ORGANIZATION_RECOVERY.md) | Defines current spoken and typed journal organization, saved-result reuse, application, and retry boundaries. | Purpose header and scope/current-state wording reconciled |
| [docs/PERSONAL_DASHBOARD.md](../PERSONAL_DASHBOARD.md) | Explains the separate read-only owner web dashboard, authentication, metadata projections, and test/deployment procedure. | Purpose header added; existing body retained |
| [docs/PERSONAL_PROFILE.md](../PERSONAL_PROFILE.md) | Explains reviewed profile choices, automatic context controls, local evidence processing, and current Talk history sampling. | Purpose header and scope/current-state wording reconciled |
| [docs/PERSONAL_TIMING.md](../PERSONAL_TIMING.md) | Explains evidence-linked sleep/wake parsing, cache maintenance, descriptive statistics, and Talk context limits. | Purpose header and scope/current-state wording reconciled |
| [docs/PRIVACY_BACKUP.md](../PRIVACY_BACKUP.md) | Defines actual app-managed backup coverage, local protection, retention, and recovery limitations. | Purpose header and scope/current-state wording reconciled |
| [docs/PROFILE_BACKUP.md](../PROFILE_BACKUP.md) | Defines the cloud-backed subset of profile decisions, owner/revision checks, and conflict-strict restoration. | Purpose header added; existing body retained |
| [docs/RELEASE_RESOURCE_PRIVACY.md](../RELEASE_RESOURCE_PRIVACY.md) | Defines the final-artifact resource privacy gate, its reproduction commands, and evidence limits. | Purpose header and scope/current-state wording reconciled |
| [docs/SERVER_CHECKPOINT_RECOVERY.md](../SERVER_CHECKPOINT_RECOVERY.md) | Preserves the earlier daily-v2 server-copy discovery and reviewed acceptance protocol used by retained compatibility paths. | Purpose header and scope/current-state wording reconciled |
| [docs/SEVEN_IMPROVEMENTS_REVIEW.md](../SEVEN_IMPROVEMENTS_REVIEW.md) | Preserves the November 6 assessment of seven improvement areas and their then-current evidence gaps. | Purpose header and scope/current-state wording reconciled |
| [docs/SHEETS_RETIREMENT.md](../SHEETS_RETIREMENT.md) | Explains removal of Google journal sync, retained local schema compatibility, and separate hosted Apps Script retirement. | Purpose header added; existing body retained |
| [docs/STATUS.md](../STATUS.md) | Records current integration, delivery evidence, unresolved gaps, and blockers. | Purpose header and scope/current-state wording reconciled |
| [docs/SUPABASE.md](../SUPABASE.md) | Defines the cloud data contract, table relationships, authentication, synchronization, restoration, and migration boundaries. | Purpose header and scope/current-state wording reconciled |
| [docs/TURN_CAPTURE_STAGE.md](../TURN_CAPTURE_STAGE.md) | Defines current schema-4 session capture, exact revision acknowledgments, cloud representation, and compatibility/rollback boundaries. | Purpose header added; existing body retained |
| [docs/VERIFICATION.md](../VERIFICATION.md) | Defines operating and acceptance procedures and preserves source-specific test, installation, and service evidence. | Purpose header and scope/current-state wording reconciled |
| [docs/WORKFLOW_IMPLEMENTATION.md](../WORKFLOW_IMPLEMENTATION.md) | Records the stages, verification, and delivery gates for the PR #30 workflow-ownership restructuring. | Purpose header and scope/current-state wording reconciled |
| [docs/app-store/AGE_RATING_DRAFT.md](../app-store/AGE_RATING_DRAFT.md) | Records draft age/content questionnaire answers, supporting evidence, and unresolved audience and AI-safety decisions. | Purpose header added; existing body retained |
| [docs/app-store/README.md](../app-store/README.md) | Contains unpublished App Store listing copy, branding/icon proposals, and synthetic screenshot provenance. | Purpose header added; existing body retained |
| [docs/history/2026-11-03-readback-diagnosis.md](../history/2026-11-03-readback-diagnosis.md) | Historical reference: preserves the November 3 readback defect diagnosis and pre-install status. | Historical body preserved; purpose header added |
| [docs/history/2026-11-03-system-reader-reverted.md](../history/2026-11-03-system-reader-reverted.md) | Historical reference: preserves the rejected and reverted iPhone/system-reader experiment. | Historical body preserved; purpose header added |
| [docs/history/2026-11-04-quote-organization.md](../history/2026-11-04-quote-organization.md) | Historical reference: preserves the superseded quote-validation organization workflow. | Historical body preserved; purpose header added |
| [docs/history/2026-11-06-daily-source-superseded.md](../history/2026-11-06-daily-source-superseded.md) | Historical reference: preserves the superseded owner/day dialogue-source decision. | Historical body preserved; purpose header added |
| [docs/history/2026-11-08-interruption_recovery.md](../history/2026-11-08-interruption_recovery.md) | Historical reference: preserves the pre-full-transcript recovery and source-choice protocol. | Historical body preserved; purpose header added |
| [docs/history/2026-11-08-organization_recovery.md](../history/2026-11-08-organization_recovery.md) | Historical reference: preserves the superseded sentence-placement organization contract. | Historical body preserved; purpose header added |
| [docs/history/2026-11-08-turn_capture_stage.md](../history/2026-11-08-turn_capture_stage.md) | Historical reference: preserves the older compact schema-3 capture contract and activation controls. | Historical body preserved; purpose header added |
| [docs/history/README.md](../history/README.md) | Indexes superseded documentation and explains how to use historical evidence safely. | Purpose header and scope/current-state wording reconciled |
| [docs/history/daily-v2-rollout.md](../history/daily-v2-rollout.md) | Historical reference: preserves the daily-v2 canary rollout, proofs, and original acceptance gates. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/AGENTS.md](../history/pre-consolidation/AGENTS.md) | Historical reference: preserves pre-consolidation repository instructions. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/GoogleAppsScript/README.md](../history/pre-consolidation/GoogleAppsScript/README.md) | Historical reference: preserves pre-consolidation Google Sheets sync and deployment instructions. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/README.md](../history/pre-consolidation/README.md) | Historical reference: preserves pre-consolidation project overview and former application flows. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/REQUIREMENTS.md](../history/pre-consolidation/REQUIREMENTS.md) | Historical reference: preserves pre-consolidation product requirements and dated overrides. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/docs/INLINE_JOURNAL.md](../history/pre-consolidation/docs/INLINE_JOURNAL.md) | Historical reference: preserves pre-consolidation the inline journal design. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/docs/LIVE_VOICE_DESIGN.md](../history/pre-consolidation/docs/LIVE_VOICE_DESIGN.md) | Historical reference: preserves pre-consolidation the early live-voice design and rollout. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/docs/RELIABILITY.md](../history/pre-consolidation/docs/RELIABILITY.md) | Historical reference: preserves pre-consolidation migration, voice, and Sheets reliability incidents. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/docs/UI_AUDIT.md](../history/pre-consolidation/docs/UI_AUDIT.md) | Historical reference: preserves pre-consolidation the October 7 interface audit. | Historical body preserved; purpose header added |
| [docs/history/pre-consolidation/docs/WHOLE_DAY_RECORDING.md](../history/pre-consolidation/docs/WHOLE_DAY_RECORDING.md) | Historical reference: preserves pre-consolidation the earlier on-device whole-day recording workflow. | Historical body preserved; purpose header added |
| [server/live-gateway/README.md](../../server/live-gateway/README.md) | Defines the isolated AI gateway runtime, configuration, authorization, controls, and remaining deployment gates. | Purpose header added; existing body retained |
| [server/live-gateway/tests/README.md](../../server/live-gateway/tests/README.md) | Explains how to reproduce the disposable local SQL/Auth gateway regression gate and its safety limits. | Purpose header added; existing body retained |
| [docs/DOCUMENTATION_AUDIT.md](../DOCUMENTATION_AUDIT.md) | Records this audit and its complete inventory. | New audit record; not another current-state authority. |

| [.github/pull_request_template.md](../../.github/pull_request_template.md) | Records scope, documentation impact, base freshness, verification, and delivery gates for each PR. | New PR checklist template. |

## Documentation checks

The original audit verified 68 purpose statements; the maintenance follow-up adds the PR template for a total of 69. Current local document targets and heading anchors resolve; archived snapshot bodies are byte-identical after removing only their added purpose header. Whitespace and Markdown-only scope checks pass. No app rebuild or runtime tests were run for this documentation-only change. Independent review is pending.

## Keeping documents current through merges

The follow-up adds the mandatory AGENTS gate, detailed branch/documentation procedure in DEVELOPMENT_RELEASE_WORKFLOW, a PR evidence checklist, and offline documentation checks in scripts/check_documentation.py. GitHub Actions runs the checks on PRs and main pushes after integration; hosted execution and required-check enforcement are not claimed here. Source review still owns factual accuracy. The checker is tooling only and introduces no app behavior or service deployment.
