# Entry deletion, retention and uninstall checkpoint

**Document purpose:** Records observed deletion, restoration, sign-out, and uninstall boundaries, plus an unimplemented deletion proposal. Use it to identify product decisions and safety requirements before designing an actual deletion feature.

## Engineering brief

Goal: establish real per-entry deletion/retention/uninstall behavior using disposable fixtures, without deleting user data or guessing deletion scope. Current code has no per-entry delete UI/RPC/tombstone protocol. Outcome: reproducible local/SQL boundary tests and an explicit design/gate, not an unsafe Delete button. Approach: inspect actual stores, keys, readers/writers and FKs; simulate local removal/restore, cloud deletion/retry and existing retired-session protection. Only confirmed safe defects would change runtime. Acceptance: distinguish absence from deletion, surface resurrection/dependency limits, preserve existing behavior. Verification: synthetic SwiftData and new unlinked PostgreSQL database with full current migrations, no hosted connection/credentials. Rollback: test/docs-only change; no schema/store release. Open decisions: whether entry means a whole dated journal or a source session, which related evidence to erase, undo/retention period and external-copy handling.

Independent branch `feature/entry-deletion-audit` from PR #1 (`2dd418f`). Do not import PR #4 gateway, #5 consent, #6 packaging or #7 label declarations. Pending public-account branch changes signed-out store access/owner checks and must be reconciled with any future deletion authorization. Future deletion would touch sync/restore/source/worker code also used by PR #1/#4/#5; this checkpoint intentionally avoids those runtime files. Docs may need normal reconciliation; no runtime dependency on those PRs is added.

## Observed behavior and relationships

| Record/store | Identity and relationship | Current deletion/retention behavior |
| --- | --- | --- |
| Local DailyEntry | unique civil dayKey | No dated-entry delete UI or deletion intent. Removing a model is local absence, not cloud deletion. Journals have no age eviction. |
| Local AIFinding / pending HWMT | dayKey, source revisions/ranges in JSON | Independent SwiftData model, not a cascade child of DailyEntry; removing the day model leaves it. Pending work/results need explicit disposition. |
| Local VoiceConversation, fragments, contribution | UUID/session, scalar conversationID/dayKey | No SwiftData relationship cascade. Raw evidence/receipts remain when only the day model is removed. Outbox, retry, recovery and source-choice JSON are separate stores. |
| Cloud journal_entries | owner/day parent | Authenticated clients have SELECT/INSERT/UPDATE, not DELETE; sync RPC is an upsert/CAS protocol. Absence is not a deletion command. |
| Cloud daily_findings, session_contributions | owner/day FKs to journal_entries; receipt also FK to source session | Restrictive FKs prevent an admin deleting a referenced day without dealing with its children. Receipts are duplicate-prevention/source revision evidence, not redundant IDs. |
| Cloud session_conversations | owner/session, immutable original day metadata | Raw script is independent from the organized day; day column is not a journal-parent FK. It may still be retrieved if the organized row is gone. |
| Cloud hwmt_backend_jobs / sources | job FK to journal day; sources FK to job and raw session | Active jobs/leases/in-flight model results must be fenced by any future deletion protocol; must not recreate findings or consume deleted evidence. |
| Cloud profile_decisions / local profile/timing/recent caches | owner; source references are JSON/app logic, not day FKs | No automatic cascade from journal day. Decide removal/rebuild/redaction of derived context; otherwise facts may remain after source deletion. |
| Audio | app-owned CAF + recovery/cleanup ledger | Conditional two-day execution cadence, not fixed maximum age. Existing holds/unmanaged recordings remain. No proven secure erase or backup erasure. |
| Diagnostics / usage / credentials | separate owner partitions/files/Keychain | Diagnostics bounded to 2,000 events/1 MiB per partition, at most four partitions, seven-day pruning when code runs. Usage/credentials have different retention. Not a per-entry cloud deletion mechanism. |
| Google Sheet / private exports / OS and server backups | independent copies | Sheet sync is retired; its historical protocol had no delete. Deleting a row elsewhere does not clear these copies. No propagation or configured backup-expiry proof. |

These are source/migration facts, not a new hosted schema audit or physical phone observation. No hosted calls were needed in this task. The retirement tombstones protect only explicitly retired raw test-session identities; no general journal-day/account deletion tombstone exists. They preserve phone copies deliberately and are not an erasure feature.

## Disposable proof and what it does not prove

`EntryDeletionBoundaryTests` uses synthetic in-memory/persistent SQLite stores and the actual SupabaseSnapshots capture/restore functions:

- Removing a local day leaves no deletion record in captured snapshots. An old cloud snapshot restores that day, repeated restore remains one row.
- Removing only a day leaves finding, raw conversation, caption piece and contribution receipt intact, because these have scalar references rather than cascades.
- Actual SQLite reopen preserves the missing local row, but subsequent cloud restore brings it back once. Reopen is not a tombstone.
- A fresh empty local store can restore a synthetic snapshot representing a retained cloud copy; the restored conversation has no audio filename. This uses the full lossless/legacy snapshot compatibility path and models loss of the app container, **not an actual Supabase acknowledgment, active checkpoint acceptance, uninstall, full backup completeness or guaranteed recovery**.

`entry_deletion_boundaries.sql` runs the real migration chain and sync/checkpoint functions in a new disposable database. It proves owner DELETE denial, restrictive journal/finding FK, stale revision conflict after administrative deletion, successful fresh expected_revision=0 recreation of that same synthetic day, duplicate-free replay, nonowner read/API denial and rejection of an explicitly retired raw-session checkpoint. Fixtures roll back. The known historical retirement guard's existing native test also verifies pending/paused/reopened source uploads remain suppressed while text is retained. These protections must not be relabeled as general per-entry deletion.

A stale locally held revision often prevents accidental cloud resurrection, but a fresh/lost receipt can validly create the absent row. Revisions alone therefore cannot establish durable deletion. Conversely, local-only removal followed by restore can resurrect a retained cloud row. `JournalView.ensureEntry` may create a blank editable-day row on return, and local HWMT enrollment can create a missing journal parent from retained session evidence. A future deletion barrier must cover these creation paths too, not just restore/upload. Both outcomes are **current unsupported deletion boundaries**, not regressions in a user-delete feature that already exists. No runtime patch is justified until scope/undo behavior is chosen; adding an incomplete Delete button would imply a guarantee the current protocol cannot deliver.

## Uninstall versus offload, sign-out and account deletion

[Apple storage guidance](https://support.apple.com/en-us/108429) distinguishes Offload (keeps documents/data) from Delete App (removes app and related device data). Neither requests journal deletion from Supabase or Google. No app uninstall callback is implemented; once removed the app cannot run its cleanup/upload scheduler. Local-only unsent captions, outbox, unfinished organization, recovery choices, audio and profile/cache state may be lost with the container. Only confirmed cloud coverage can restore what was actually uploaded. Exact OS/Keychain/system-backup behavior must be tested on a disposable installation; do not assume Keychain credentials are erased or guaranteed to survive.

Reinstall could restore cloud journal data after supported sign-in/restore, or OS backup may restore a container. A public Release must also satisfy the separate PR #6 private-seed exclusion. The personal Debug build can reimport its private bundled history, which is another reason it is not a distributable build. No real app was uninstalled/reinstalled here.

Sign-out is not deletion. The separate public-account branch hides/protects local data while signed out and preserves same-owner return/unsynced material; it must not be turned into a wipe. Auth account deletion is different again: current FKs do not implement an account-erasure cascade, and there is no complete in-app account deletion flow. [Apple's account-deletion guidance](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-account-deletion/) is a separate public-release requirement, not fulfilled by sign-out or uninstall.

## Proposed minimum safe protocol — not implemented or approved for deployment

Define entry as a dated organized journal, or explicitly choose to erase its associated raw session material too. A session can cross midnight; deleting a day must not silently cut another day's speech from an immutable full script. Do not reinterpret the earlier exact historical test-data removal approval as a general erase policy.

1. An authenticated user chooses the exact day/session scope and any undo window. Queue an owner-scoped durable deletion request locally **before** hiding/removing anything. Preserve an unacknowledged intent across offline/relaunch; UI must distinguish pending from confirmed.
2. A server transaction validates owner/scope/revisions, takes the same writer locks and records a minimal durable deletion barrier. Fence worker leases and all old/new direct/RPC upserts. Remove/retire dependent receipt/job/source/finding rows in defined order, then the selected parent; raw sources and profile references follow the explicit scope. Do not grant unrestricted table DELETE as a shortcut.
3. Acknowledge the exact operation ID/scope/deletion generation. Only then finalize the selected local cleanup; local failure must retry without re-uploading the removed source. Outboxes/recovery/partial progress/cache readers and any in-flight model result must respect the barrier too.
4. Every upload, restore, old-device reconnect, imported backup and source/recall path checks authoritative owner-scoped deletion state. An old backup cannot revive a deleted identity. A genuinely new entry on the same day needs explicit generation/restore semantics; do not permanently blacklist the day accidentally.
5. Decide how long minimal deletion barriers survive, versus offline clients/backup horizons; deleting them too early permits resurrection. Define independent external Sheet/export/provider/backup handling and honest completion/retention wording. App unlink is not secure flash erasure.

This is a design boundary, not a new schema proposal to deploy. Before implementation, document actual tables/keys/FKs/JSON references, old-writer cutoff, authorization, rollback and backup behavior in SUPABASE.md; review separately. No artificial children or receipt deletion without preserving their guarantees.

## Decisions and release gates

- Does deleting a journal day also delete raw sessions/audio/findings/pending HWMT and profile-derived context? What happens to cross-midnight sessions and manual text combined with several sessions?
- Immediate permanent removal or reversible trash/undo, and for how long? What does a new journal on the same date mean?
- Are independent Sheets copies, exports, diagnostic/usage records and provider/server/device backups in scope? What retention can actually be verified, and what cannot be erased immediately?
- How long must a minimal owner-scoped tombstone remain to block offline/old-backup resurrection? Account deletion and all-account credentials/consent are separate scopes.
- Then implement an owner/generation-fenced end-to-end protocol and test old clients, offline delete/retry, delayed upload/model response, cross-account access, restore/reinstall and worker races before any production change. A signed phone build needs the [current device-update coverage/risk preflight](DEVICE_UPDATE_POLICY.md), idle-phone and advance-notice gates; do not create a phone-to-Mac data copy. No runtime deletion feature is delivered by this checkpoint.

## Reproduction and evidence

Run the native EntryDeletionBoundaryTests plus SupabaseBackupTests and ConversationTurnCaptureTests with the existing MirrorJournalUnitTests scheme. SQL uses existing installed/cached PostgreSQL only:

```sh
python3 supabase/tests/run_entry_deletion_boundaries.py --disposable \
  --seed-status /private/tmp/marked-synthetic-status.json \
  --binary-root /private/tmp/existing-native-cache/slim-services
```

The runner refuses running/unmarked/non-temporary/non-synthetic seeds, starts only its owned process, creates a new database, fingerprints seed Auth before/after, keeps all fixture changes there and stops its process. No remote URL/download/install. Initial fresh-init attempt was unavailable because cached postgres.bki is missing; the existing stopped marked synthetic cluster was used instead. A first SQL fixture expected an empty response from a nonowner RPC; the real function correctly denied access, so the assertion was corrected to expect denial. These were test setup/expectation issues, not app fixes.

Final proof: 52 focused native cases passed with zero failures/skips; complete local PostgreSQL migration/boundary/rollback suite passed on 17.11, seed Auth unchanged and owned service stopped. Evidence paths and exact coverage are in [Verification](VERIFICATION.md#individual-entry-deletion--uninstall-boundaries). No new runtime fix or general deletion feature is claimed.
