# Release resource privacy gate

**Document purpose:** Defines the final-artifact resource privacy gate, its reproduction commands, and evidence limits. It prevents unapproved bundled resources but does not establish overall privacy compliance or release readiness.

## Engineering brief

Goal: stop the private owner archive and accidental personal fixtures from entering distributable app bundles, preserving originals and existing user stores. Independent branch based on the current PR #1 journal workflow; no dependency on consent PR #5 or credential PR #4.

Cause: the app target uses PBXFileSystemSynchronizedRootGroup for MirrorJournal. Its implicit resources include the ignored Resources/JournalEntries2025.json; Git ignore affects commits, not Xcode membership. Release logs prove CpResource into the flat .app. Startup unconditionally calls the bundled importer, which would also show a missing-archive error after simply excluding it. Old test builds may leave xctest plugins/fixtures in reused product directories.

Approach: Release-only source exclusion patterns for data/recording/document/fixture formats, with ConversationGuide.txt explicitly retained; a post-build artifact allowlist and standalone final-product checker reject unexpected files, test plugins and symlinks. Inspect embedded Live Activity/approved dependency bundles too. Release startup never imports the personal seed and treats its absence normally. Debug personal bootstrap and synthetic import/restore behavior remain available; originals are never moved or deleted.

Verification: preserve a private before/after source digest; test checker with synthetic bundles and negative private/nested/renamed fixtures; demonstrate rejection of the existing contaminated product without printing contents; build/inspect the resulting Release bundle and required guide/extension; run relevant native/offline checks. Quarantine an inactive stale generated app privately if needed instead of deleting it. No app install, launch of real voice, provider call, deployment, merge or live-system change.

Limitations: artifact inventory/hash checks do not semantically detect personal text deliberately placed inside approved source, executable strings, plist metadata or reviewed compiled resources. Future resource/package additions require allowlist review. Final exported/signed device/archive/IPA needs its own check; Simulator proof does not establish App Store acceptance or resolve separate account/credential/consent gates. Never distribute the personal Debug bootstrap build.

## Implemented contract

The default service/distribution check also rejects `JournalResponsesAcceptanceEnabled=YES`. The explicit `--allow-responses-acceptance` option is only for the [internal stage-five phone build](STAGE_FIVE_ACCEPTANCE_ROLLOUT.md); it retains all resource/endpoint checks and reports that public distribution is not approved. Normal builds set the flag to `NO`. This is a signed-build/per-launch test fixture, not authorization to activate hosted access.

`EXCLUDED_SOURCE_FILE_NAMES` is set only on the project's Release configuration, so app-owned Release targets exclude raw JSON/text/database/recording/document files. The app's `INCLUDED_SOURCE_FILE_NAMES` keeps its reviewed ConversationGuide.txt. Debug personal bootstrap is retained but off by default. Startup requires `JOURNAL_IMPORT_PRIVATE_ARCHIVE_OWNER` containing the authenticated account UUID; signed-out, device-only and different-account scopes cannot enable it. Do not set it for customer or shared testing. Existing imported data is untouched. A personal Debug bundle remains unsuitable for public distribution. `JournalArchiveImporter.bundledImportEnabled` is compiled false outside DEBUG; the bundled import returns nil before looking up a file or touching journals. Existing explicit import, merge/hash repair and cloud restore paths are unchanged.

`scripts/build_verified_release.sh` builds the canonical Simulator Release product, then runs the strict checker and deep/strict signature verification after Xcode metadata/signing finish. Script sandboxing remains enabled. A pre-sign build phase was rejected during development: sandbox literal inputs cannot enumerate all nested directories, while recursive finished-product inputs create a build cycle. No scan errors are ignored. A plain Xcode build alone is **not** release clearance; use the wrapper and always scan the final exported app too.

The checker requires main/extension executable Mach-O headers, exact bundle identities, guide equality and the pinned dependency privacy manifest. It rejects symlinks, unreadable directories, unknown files/test plugins/directories and malformed/missing metadata. It reads only approved guide/platform metadata/executable headers, not unexpected resource bodies. Errors never print unknown filenames or file contents. Future legitimate resources/dependencies require explicit allowlist review. The standalone script accepts an .app or canonical app in .xcarchive and never mutates either. This is a resource-membership gate, not a universal credential/content detector or signature validator.

## Reproduction

```sh
PYTHONPYCACHEPREFIX=/tmp/release-privacy-pycache python3 -m unittest discover -s scripts -p test_release_artifact.py -v
sh scripts/build_verified_release.sh
python3 scripts/verify_release_artifact.py --bundle work/SessionSavingDerivedData/Build/Products/Release-iphonesimulator/MirrorJournal.app
codesign --verify --deep --strict work/SessionSavingDerivedData/Build/Products/Release-iphonesimulator/MirrorJournal.app
```

For an archive, pass `--bundle /private/path/Journal.xcarchive`; for an exported IPA, inspect its extracted canonical .app privately with the same script after export. Do not pass a test-host or personal Debug app as a release artifact. Keep user data, bundles and proof reports outside Git. Routine unit tests use synthetic imports; the pre-existing private archive-metadata check is now optional via JOURNAL_VERIFY_PRIVATE_ARCHIVE=1, never a normal CI requirement.

## Evidence and limitations

The original archive is unchanged byte-for-byte, including size/modification time/mode, verified privately before/after. No original was moved or deleted. Private evidence: `/tmp/journal-release-resource-gf6a2hvt/source-before.json`, `source-after.json`, `final-proof.json`. Inactive stale/first-clean generated app products and synthetic fixtures were retained in that protected temporary directory, not installed or distributed.

Ten synthetic checker tests pass (`/tmp/release-resource-python-final.log`), including unreadable directories and missing executables. Final offline native verification: 542 XCTest cases (one intentional private-archive skip), zero failures, plus 11 Swift Testing cases. Paid Live/native-network suites were excluded. Actual Release builds prove the source archive is excluded, the guide matches, main/Live Activity binaries and pinned privacy resources survive, and synthetic raw JSON in both app/extension source groups is excluded. Adding an unexpected synthetic .data file to an otherwise built app causes the unchanged-source incremental build wrapper to fail; retaining that fixture privately and rebuilding passes. Private logs: `source-fixture-exclusion-build.log`, `incremental-rejection.log`, `final-clean-build.log`, `final-artifact-check.log`; final wrapper logs `/tmp/release-resource-wrapper-final.log`, `/tmp/release-resource-wrapper-negative.log`, `/tmp/release-resource-wrapper-restored.log`. The final standalone check approves 18 files; deep/strict Simulator signature verification passes. No private text was printed or added to Git.

Initial experiments exposed the pre-sign sandbox/dependency issue described above; the final wrapper scans the finished product instead. A stale xctest plugin in the reused Release product was rejected and the inactive generated product retained before rebuilding fresh at the canonical path. Independent review reproduced missing-executable and silently unreadable-directory gaps; both now reject and regressions pass. The build/standalone checks do not semantically detect personal data intentionally placed in approved source/executables/metadata. They do not scan runtime user stores or alter backups. Final signed device/archive/export and physical startup remain unverified; no phone install, live change, paid request, deployment or merge occurred. Separate PR #4 credential hosting, PR #5 consent rollout and account-release gates remain open. No claim of overall App Store readiness.

## Integrated privacy-manifest follow-up

The integrated `feature/app-privacy-manifest` audit added the reviewed main app PrivacyInfo.xcprivacy to this strict allowlist and requires it to match source bytes. Its current artifact contains 19 approved files; the original 18-file proof above predates that addition. This does not permit arbitrary xcprivacy files in other locations or modify private-resource exclusions. [Draft labels, SDK gaps and current proof](APP_STORE_PRIVACY.md).

## Pinned WebRTC framework

PR #40 requires exactly `Frameworks/WebRTC.framework`. The checker allows its executable, identity plist, pinned privacy manifest and standard signing metadata. It rejects extra siblings, resources and symlinks. Configured Release endpoint fields must use hosted HTTPS syntax. The checker rejects Tailscale, local hostnames and IP literals. Verify the final configured hostnames against the approved hosted services before distributing.

The independent provenance check used SwiftPM revision `3b7fca3bf68209386d7c9818235bd178281f90af` at WebRTC `158.0.0`. The freshly downloaded XCFramework archive matched the checksum in the pinned Package.swift. Applying Xcode’s recorded `strip -D -S -no_atom_info` operation to the upstream iOS slice produced an executable identical to the unsigned device Release bundle’s copy. The framework plist and privacy manifest also matched. This comparison verifies the tested artifact and is separate from the recurring resource checker. Repeat artifact and signing verification for the signed TestFlight archive and final export. [Delivery status](STATUS.md#private-gpt-live-webrtc).

## Shared service configuration preflight

Default `scripts/verify_release_artifact.py --bundle <app-or-archive>` also requires a public Supabase origin/publishable key, same-project Talk/organizer endpoints and no relay override. Both app configurations derive these endpoints in the tracked xcconfig; an ignored file supplies public connection inputs only. This rejects an empty/private-network release configuration without changing app identity, signing or data. It validates configuration shape, not server deployment or availability. Use `--privacy-only` only for explicitly synthetic compile/resource checks; that result never certifies distribution. Repeat the default check on the exact signed app/archive and final export under the existing release gates. [Audit and limitations](UNIFICATION_AUDIT.md).
