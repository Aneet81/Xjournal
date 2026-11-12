# Development and release workflow

This is the operating plan, not evidence that a public release has shipped. Read [Git rules](../AGENTS.md#git-workflow-review-and-release-gates), [Status](STATUS.md) and [Verification](VERIFICATION.md) before work. The latest owner instruction is [no phone-to-Mac snapshots](DEVICE_UPDATE_POLICY.md); it governs even while PR #14 is unmerged.

## Verified current setup (November 12, 2026)

- One root `MirrorJournal.xcodeproj`, shared `MirrorJournal` scheme. Launch/Test/Analyze use Debug; Profile/Archive use Release (`xcshareddata/xcschemes/MirrorJournal.xcscheme`). There is no separately configured staging app in this baseline.
- App Debug and Release both use `com.aneet.mirrorjournal`, automatic signing, the same configured team and `Config/Supabase.xcconfig` reference. The extension identity is `com.aneet.mirrorjournal.liveactivity`. `SupabaseBackup` reads the same environment/Info.plist configuration path in either configuration. Changing configuration alone does not select a test database or isolate accounts, data or billable services. Do not print keys while checking resolved settings.
- A Debug build can include developer-only import/test behavior. Release is a different configuration, not proof of privacy, credential safety, correct signing or App Store readiness. Inspect the final artifact and all release dependencies below.
- Remote open-PR metadata identifies PR #1 head `2dd418fd3e6e460cc3b2d9ab3cbc5f027b71c84a`, based on main `abbd66097e664d1b8cce8e7a3fd91c5a1e77342e`. This document is based on PR #14 head `c394230391f7e922153ead96b162f6adc1b97f17`, which includes PR #1 plus the device-update policy. These are inspected references, not an approved release candidate.
- The inspected pre-task baseline contains no `.github/workflows`. GitHub's repository Actions runs API returned `total_count: 0`. The connector rejected the workflows-list endpoint as unsupported, not an authorization denial; no workflow inventory was obtained there. External automation, repository hooks and hosting integrations were not fully inspected. Do not infer their absence from zero Actions runs.
- Git commit records local source; push publishes it to the remote branch. The owner authorizes verified task-branch commits/pushes and PRs, not direct main pushes, merges or production changes. No verified native build/sign/upload automation is established by this audit. The dashboard's recorded Vercel deployment is separate from iOS distribution; its current hosting settings were not rechecked here.

**Merging or tagging does not by itself update the Mac checkout, build an app, sign it, install it, upload it to TestFlight or publish it.** No automatic version of those steps is verified here. Recheck actual automation/integrations before any future merge/tag; a future trigger could change that behavior.

## Manual preparation candidate

A separate [manual preparation workflow](MANUAL_RELEASE_PREPARATION.md) is now proposed in this task branch. It is not active until approved integration into main and has not run on GitHub; the zero-run observation above predates activation. It only checks unsigned Simulator candidates and does not replace archive/signing/TestFlight gates.

## Development loop

1. Inspect branch, working tree, current Status and task dependencies. Preserve unrelated changes and ignored private data. Use a focused task branch and the appropriate PR base; keep main stable. Use the existing project and canonical build-output location `work/SessionSavingDerivedData`, not another exported app project.
2. Implement the authorized scope, run relevant local/isolated tests and inspect effects on existing data, privacy, retries and services. Debug does not make real services disposable: use synthetic fixtures and isolated test services explicitly. Paid calls and production operations require their applicable authorization.
3. Inspect the staged diff; exclude credentials, personal contents, backups and artifacts. Commit, push, verify the remote SHA and create/update the focused PR. Obtain independent review for significant changes and report failures/skips accurately. Never merge without explicit approval.
4. A feature branch may be physically tested before merge. Follow the device-update policy: same identity, in-place update, no active Talk interrupted, advance notice, disclose unsynced/local-only coverage gaps without exporting phone data. An ordinary authorized update does not require an empty queue. Keep existing backups intact. Phone acceptance is separate from automated tests and merge approval.

## Proposed release procedure — explicit gates, not executed here

1. **Select the source.** Resolve dependency and product/security gates; obtain approval for the exact candidate commit. A branch name or moving main is insufficient provenance. A tag is optional and separately authorized; record the commit it resolves to. Do not create a release tag as a substitute for verification.
2. **Prepare a clean release checkout.** Explicitly fetch and check out the approved commit detached in a controlled Git worktree/checkout of this same repository; use its root project, not a generated export or separate app project. Verify `git rev-parse HEAD`, tracked/untracked status, submodules if introduced, and resolved dependency pins. Do not copy ignored personal archives, credentials or developer caches into it. A clean Git status alone cannot prove ignored private files are absent. Build outputs stay in the established build-output layout, separately identified from the candidate source. Do not replace an active build or installation.
3. **Verify the integrated tree.** Re-run relevant final-candidate regressions and release-resource/privacy checks. Older branch totals and Simulator success do not prove the new combined tree. Inspect effective backend/gateway configuration, consent and enrollment flags, migration compatibility and deployed dependencies without exposing secrets. Any required production deployment/migration needs its own concrete approval and hosted acceptance; app release approval does not cover it.
4. **Archive and sign explicitly.** In Xcode select the approved checkout's root project/scheme, generic physical iOS destination and Release Archive action. Record the resolved version/build number, Xcode/SDK versions, target/team/bundle IDs and dependency lockfile. Verify app and extension provisioning/entitlements, signed artifact contents, resource exclusions and privacy manifests. Do not claim a Simulator Release build is a distribution archive. Set a unique upload build number through a reviewed change; the baseline project still records version 1.0/build 1. No archive/export/signing configuration or Apple membership was validated by this documentation change.
5. **TestFlight gate.** Confirm Apple Developer membership, App Store Connect app/bundle access and distribution signing first. Upload only the approved archive through an explicitly authorized action, wait for processing, resolve export-compliance/privacy declarations and choose testers. Record the exact App Store Connect version/build and upload result. Test the delivered TestFlight artifact on a physical device, including account/consent, existing-data continuity, Talk/End, interruption/offline retry, cloud acknowledgments and recall. Follow the no-snapshot device preflight. Report real model/hosted/physical evidence separately; do not activate microphones or paid services unattended.
6. **Publish separately.** TestFlight acceptance is not public release approval. Obtain explicit submission/publication approval and satisfy listing, age, privacy, export, support and backend gates. Track phased release/monitoring and a reviewed rollback plan. An older binary can be incompatible with newer schema or consent requirements; never uninstall/reset or reverse production migrations as an assumed rollback.

## Open dependencies and where their detail lives

Remote open PRs were inspected on November 12. This map describes dependencies; it does not merge them or declare them accepted. Recheck exact heads before integration.

| Work | Current dependency / guidance |
| --- | --- |
| Foundation | [PR #1](https://github.com/Aneet81/Xjournal/pull/1), main base; saving/organization/backend changes require final-tree verification. |
| Account access | [PR #3](https://github.com/Aneet81/Xjournal/pull/3), base `docs/git-workflow-rules`; keep enrollment and sign-out/data isolation decisions explicit. |
| Credentials and consent | [PR #4](https://github.com/Aneet81/Xjournal/pull/4) and [#5](https://github.com/Aneet81/Xjournal/pull/5) derive from #1; [#11](https://github.com/Aneet81/Xjournal/pull/11) integrates consent on #4. Use its `docs/GATEWAY_CONSENT_INTEGRATION.md` and `docs/OPENAI_CREDENTIAL_CHECKPOINT.md`; gateway deployment/configuration and acceptance remain separate. Do not blindly apply #5 again over #11. |
| Private resources and privacy | [PR #6](https://github.com/Aneet81/Xjournal/pull/6) derives from #1; [#7](https://github.com/Aneet81/Xjournal/pull/7) depends on #6. Read their `docs/RELEASE_RESOURCE_PRIVACY.md` and `docs/APP_STORE_PRIVACY.md` at integration. Private archive exclusion/artifact checks must be integrated before public distribution. |
| Deletion/uninstall | [PR #8](https://github.com/Aneet81/Xjournal/pull/8), base #1; `docs/ENTRY_DELETION.md`. Audit does not itself implement a complete deletion feature. |
| Listing and age | [PR #9](https://github.com/Aneet81/Xjournal/pull/9) and [#10](https://github.com/Aneet81/Xjournal/pull/10), base #1; listing and age drafts under `docs/app-store/`. Latest #9 remote head is `4225b2c484e9159d82201b5c637c7ea99e815001`; do not use an older local branch as current branding proof. |
| Export compliance | [PR #12](https://github.com/Aneet81/Xjournal/pull/12), base #11; `docs/EXPORT_COMPLIANCE_DRAFT.md`. Draft evidence is not a filed declaration or legal determination. |
| Device-update policy | [PR #14](https://github.com/Aneet81/Xjournal/pull/14), base #1; [DEVICE_UPDATE_POLICY](DEVICE_UPDATE_POLICY.md). Supersedes old snapshot gates in pending branches. |

Only #1, #3–#12 and #14 were returned as open. PR #13 (SELF TALK naming) is confirmed merged on November 11 at 20:09:24 UTC into its listing base, not main; #9 remains open. Merging into an unmerged dependency does not release those naming changes. Inspect actual integrated source/artifacts.

## Release provenance record

Keep a non-secret release record with: approved source SHA/tag resolution, PR/review dispositions, clean-checkout result and dependency pins; Xcode/SDK and configuration; version/build, bundle IDs, team/signing identity and entitlement summary; archive/export hashes and restricted artifact locations; exact tests with failures/skips; deployed backend/migration/config compatibility and approvals; installation/TestFlight build and physical acceptance; remaining risks, publication approval and rollback limitations. Never put keys, tokens, personal transcripts, recordings or backups in Git. A signed archive, hosted acknowledgment and installed build are distinct evidence.

## Verification of this documentation change

Source/scheme/configuration inspection, open-PR metadata and Actions-run readback support the current-setup statements. Relative links, whitespace and documentation-only diff are checked before commit. No build, archive, signing, TestFlight upload, physical install, tag, merge, production action or phone-data copy is performed. This document is a plan for those later authorized operations, not proof of their completion.
