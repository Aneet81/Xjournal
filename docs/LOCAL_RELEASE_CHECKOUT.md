# Durable local main checkout

## Purpose and location

The Mac's source-only release area is `/Users/aneetkc/Developer/Xjournal-Release`. Its `checkout/MirrorJournal.xcodeproj` is the repository's existing root project, in an **independent clone** of `git@github.com:Aneet81/Xjournal.git`. It has separate Git metadata; periodic fetches do not update development refs, branches, index or files. Development remains at `/Users/aneetkc/Documents/Codex/2026-09-26/build-ios-apps-plugin-build-ios`, including its untracked `server/` work.

This is main-source staging, **not an approved distribution candidate**. Treat main as the approved integration source under the existing Git workflow; this tool does not independently verify PR approvals. Initial source is main `abbd66097e664d1b8cce8e7a3fd91c5a1e77342e`, which still lacks pending release/privacy/security work. The previous `/tmp/xjournal-release-area-UNAPPROVED/checkout` remains untouched as earlier temporary staging; use the durable folder for this workflow.

No ignored developer files, private archives, credentials, app data or build products are copied into the clone. Debug/Release still share app identity and service configuration; a separate checkout does **not** create a separate account, backend or installed-app data container. See [release gates](DEVELOPMENT_RELEASE_WORKFLOW.md) and [device-update policy](DEVICE_UPDATE_POLICY.md).

## Updates and Xcode use

**Current trigger: user-initiated.** The periodic LaunchAgent is prepared but disabled, outside `~/Library/LaunchAgents`, because its real background SSH probe failed host verification while the same foreground read passed. A background zero-byte trusted-hosts access probe started but did not complete before being stopped; a macOS protected-folder restriction is a likely explanation, not a verified explicit denial. Do not claim unattended updates work. No key copying or permission bypass was attempted.

After a separately approved authentication fix and successful background verification, the prepared per-user LaunchAgent can check at login and approximately every 15 minutes while logged in/awake. That would not be a cloud service or exact-time scheduler. Sleep/offline periods require a later successful check; no current-source claim is made from a failed fetch.

Double-click `Sync and Open.command` in the durable folder for an immediate check followed by opening the existing project in Xcode. It waits for Xcode to quit while holding the source-sync lock. Quit Xcode when done; automatic sync does not close it, interrupt builds or change source beneath that launcher-owned session. No app is run or installed by the launcher. Opening Xcode itself can perform its normal project/dependency indexing; that is separate from the sync helper.

The helper checks the dedicated-clone marker, canonical origin, independent `.git`, detached HEAD and last verified SHA. It refuses local branch switches, manual pins, tracked/untracked edits, pauses and active Xcode/build services. After a bounded noninteractive fetch, it rejects main history that no longer descends from the last synced commit, rechecks idle/dirty/HEAD state, updates detached HEAD without reset/clean/stash, protects ignored-file collisions, then verifies clean HEAD equals the freshly fetched `origin/main` SHA. New submodules require explicit setup. Only the release clone's remote-tracking main ref can be refreshed, including to detect a remote rewrite; local source is not automatically rewound.

Any Xcode/build-service process, including development work, conservatively delays sync. Process checks are snapshots and the file lock is advisory: an unrelated manually started command can race the final check. Use the launcher for Xcode, or pause sync before release work outside it. Do not edit in this clone. Unexpected files are preserved for review rather than deleted. Unrelated ignored files may remain, so clean Git status is not a release-resource/privacy audit.

## Pinning, status and disabling

Create `.sync/PAUSE_SYNC` before pinning a separately approved candidate or running release work outside the launcher; acquire the same `.sync/sync.lock` before changing HEAD and keep the pause present throughout that work. A running check rechecks the pause immediately before checkout, but the shared lock is what serializes cooperating operators. Do not rewrite `.sync/settings.json` to bypass a held pin. A frozen candidate follows the exact-commit, build/signing, privacy, TestFlight and publication gates in the release workflow.

`.sync/settings.json` records the checkout identity and last verified SHA/time. `.sync/status.json` records the latest completed check and its result, with commit IDs only and no journal contents. Lock-rejected attempts return a result but do not replace that file. Check timestamps: an earlier successful report does not establish current connectivity. To run without opening Xcode:

```sh
/Library/Frameworks/Python.framework/Versions/3.12/bin/python3 \
  /Users/aneetkc/Developer/Xjournal-Release/.sync/sync_release_checkout.py \
  --root /Users/aneetkc/Developer/Xjournal-Release
```

The disabled definition is `.sync/com.aneet.xjournal.release-sync.plist.NOT_ENABLED`; it is not registered and cannot load automatically at the next login. If later approved, verified and enabled as `~/Library/LaunchAgents/com.aneet.xjournal.release-sync.plist`, disable it without deleting source/data:

```sh
launchctl bootout gui/$(id -u)/com.aneet.xjournal.release-sync
```

Activation is blocked pending successful background authentication and an explicit operator step; do not move/load the candidate definition as a workaround. The helper is an installed, reviewed snapshot of `scripts/sync_release_checkout.py`; fetching main does not replace it or execute code from the candidate. The local install record includes its SHA-256 and source commit. Update that tool separately after review, with the agent stopped and no launcher holding its lock.

The clone's local SSH configuration references the Mac's existing deploy-key/trusted-hosts files using absolute paths, with BatchMode, bounded connection timeout, strict host verification and host-key updates disabled. No keys or trusted-hosts files were copied/changed. Moving those existing files, changing access, or background-session restrictions can block fetches safely. Default pushes from this clone are disabled through its local push URL; the helper has no push/merge/tag operation.

## Verification and limits

Disposable real Git repositories cover advancement/idempotence; development preservation; dirty tracked/untracked files; manual pins/branches; concurrent locks; offline remotes; forced main rewrites; process inventory failure and build/edit races during fetch; ignored-file collisions; disabled checkout hooks; new submodules; and a simulated Xcode launch retaining the lock. No application or shared app-data store is opened. The offline test makes a synthetic remote unavailable; it does not disconnect the Mac.

All 34 local release-workflow tests pass (25 new sync cases plus nine existing preparation/contract cases). An independent read-only reviewer found no confirmed blocking defect in the helper/tests and identified the operational limits above; that review did not run live services. The real independent GitHub clone is clean and pinned to fetched main, and a separate foreground remote read returns the same SHA. Local preflight correctly reports `build_active` while the existing development Xcode/build service is running. Launcher syntax and candidate LaunchAgent property-list validation pass. Background GitHub access failed; it is not acceptance evidence. Full live idle catch-up and a real launcher-owned Xcode session remain unverified. No build/archive/sign/install/upload/deploy/publish action is part of synchronization.

Implementation references: [Git fetch refspecs](https://git-scm.com/docs/git-fetch), [checkout ignored-file protection](https://git-scm.com/docs/git-checkout), [ancestry check](https://git-scm.com/docs/git-merge-base), [Apple per-user LaunchAgents](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html). Exact timing/availability and approval remain external facts, not guarantees of these APIs.
