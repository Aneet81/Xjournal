# Device updates: Supabase coverage, no Mac snapshots

**Document purpose:** Defines the current safeguards for installation, updates, and rollback, including the prohibition on routine phone-to-Mac snapshots. It explains Supabase coverage limits without authorizing an installation or destructive operation.

## Current owner instruction

Do not create or require copies of iPhone app data on the Mac before development installs, updates, schema-bearing app upgrades or binary rollbacks. This includes full containers, SQLite/WAL/SHM copies, audio, transcript/outbox/recovery directories and replacement “partial” snapshots. Do not repeat a failed protected-file export or ask for unlock solely to complete such an export. Existing backups remain untouched; this policy does not authorize deleting, moving, overwriting or expiring them.

Use the existing Supabase coverage instead, accurately limited to what the current owner and exact revisions have actually saved/acknowledged. Do not disable app sync, change local retention, erase pending files or weaken receipts/source holds. A raw session acknowledgment alone does not establish organized-journal/receipt acknowledgment.

This policy supersedes old phone-backup prerequisites in rollout notes and pending branches. Historical records that a backup was made remain true evidence, not instructions to make another. Newer owner instructions take precedence even before this documentation branch is merged.

## Before an install or data-affecting operation

1. Confirm the requested action, exact build/source and same app identity/signing/data locations. Use an in-place update; never uninstall, reset, clear stores or delete recordings as a shortcut. Give the existing advance installation notice. No install is authorized by this policy change itself.
2. Establish that no active Talk or known processing will be interrupted using the owner's statement and available app/device status. If activity is uncertain, report it and settle that uncertainty; do not export the container to prove idleness. Device connection/unlock/pairing required by iOS for installation remains a separate technical constraint.
3. Use available app/UI sync/error/pending state and existing owner-scoped Supabase acknowledgments/readback to describe coverage. Do not download phone files, journal contents, databases or audio to obtain this preflight. Do not force paid organization/transcription, change accounts, switch upload flags or broaden cloud backup to make the preflight look complete.
4. **Explicitly flag before proceeding:** unsynced edits or session revisions, queued/failed/in-flight uploads, holds/conflicts, unfinished organization/results/receipts, and recordings or local-only state not covered by Supabase. Report counts/status if available; otherwise say unknown. “Supabase configured,” an old successful sync, or a cloud session row is not proof that today's/newer work is covered. Do not claim all local data is protected.
5. For an ordinary authorized in-place update, retain local data and pending work in place. Neither a new Mac backup nor an empty queue is a blanket requirement. If the specific action could erase/invalidate unprotected data, stop that destructive step, explain the exact risk and obtain the required action-time authorization or choose a preserving approach. Do not silently trade away unsynced work or audio. Production changes/deletion retain their separate approvals and rollback protections.
6. After any separately authorized update, check launch, existing app-visible journal access, pending/hold continuity and actual sync confirmations through available UI/technical status. Do not make a post-install container copy to compare hashes. Distinguish installed version, local save, raw cloud acknowledgment, journal/receipt acknowledgment and physical acceptance; report unknowns.

If app/device status is inaccessible, disclose the coverage uncertainty. Do not invent confirmation, create a snapshot workaround or reintroduce a backup-based install block. Active-conversation safety and concrete destructive-data risks still require resolution; protected reads that served only the retired snapshot workflow do not.

## What existing Supabase paths protect

This table is a code-based coverage inventory, not a fresh inspection of the phone/cloud. No install, phone read or data-affecting operation was performed for this policy update; the current phone's unsynced counts and recordings are **unknown**.

| Data | Coverage / what must be flagged |
| --- | --- |
| Organized journal fields, typed additions, ratings and supported edit markers | Current journal rows after matching owner/revision acknowledgment. New unsent edits, failures and conflicts are not protected merely because an earlier day revision exists. |
| Raw conversation | Compact session package at its acknowledged revision. Newer caption/recovery suffix/revision or pending close/upload may exist only on the phone. The cloud script is not a complete local caption-proof/ledger archive. |
| Organization receipts and findings | Session receipt/source revision and saved daily findings through their existing paths. Raw-only success does not prove organization or receipt completion. Pending provider results, partial legacy organization/checkpoints and held work can remain local-only. |
| Profile | Supported accepted statements, corrections/dismissals, source references and sharing choices only when acknowledged through profile_decisions. Not the entire local scan/timing archive or all unfinished suggestions/caches. |
| Microphone recordings | **Not uploaded by the app to Supabase.** Retained audio and unfinished recognition/recovery cannot be restored from the journal tables. Never describe the two-day cleanup cadence as a complete cloud audio backup or fixed maximum age. |
| Other local state | Pending outbox envelopes, recovery decisions/choices, retries, technical logs, usage ledger, local-only settings/permission and credentials are not a full restorable cloud image. Some backend schedule/settings exist remotely, but that does not cover every phone setting or Keychain item. |

Evidence: `SupabaseBackup.captureAvailable` uses active snapshots, revision receipts and session checkpoints; `SupabaseSnapshots` maps journal/findings/receipt records; profile backup is a restricted decision payload; local audio/recovery uses ProtectedAudioFile/AudioRecoveryLedger. [Coverage contract](PRIVACY_BACKUP.md), [cloud contract](SUPABASE.md), [profile scope](PROFILE_BACKUP.md).

App-level Supabase acknowledgment is also different from provider database disaster-recovery backups. The [Supabase backup guide](https://supabase.com/docs/guides/platform/backups) documents plan-dependent database backup features; this task did not enable paid backup/PITR, inspect project entitlements or establish a new recovery guarantee.

## Why the repeated copies happened

Earlier installation tasks required a fresh consistent snapshot and preservation hashes. That operational approach became a blanket AGENTS device-testing requirement and was repeated in Requirements, Turn Capture, HWMT, Diagnostics and timing/recovery rollout guidance. “Fresh” was applied on successive installs, causing new container/SQLite/audio copies and rechecks; locked/protected files and changing files could make that backup workflow retry or block. Historical Verification entries document those events. They are not evidence that Supabase itself requested these Mac copies or that a database defect required them.

No tracked automatic pre-install container-copy runner was found in the script audit. Earlier agent/tool procedures followed the prose gates. `scripts/supabase_backup_manifest.py` reads an already-existing private SQLite/WAL copy and emits hashes; it does not create the snapshot or run automatically at install. `verify_document_import.py` verifies reviewed import inputs/previous snapshots, not ordinary development installs. Leave these helpers and existing inputs/backups intact; do not create new phone-export inputs for a routine update. A separate explicitly requested diagnostic/import operation is scoped separately, never inferred from installation permission.

## Documentation and integration boundaries

- Root AGENTS and active Requirements/rollout pointers now use this policy. Verification/Status and completed-retirement records retain historical backup evidence with an explicit current-policy pointer; do not rewrite their past outcomes.
- Historical integration audit: then-pending branches contained old wording in PR #4/#11/#12 `docs/OPENAI_CREDENTIAL_CHECKPOINT.md`, PR #11/#12 `docs/GATEWAY_CONSENT_INTEGRATION.md`, PR #8 `docs/ENTRY_DELETION.md`, and inherited AGENTS/Decisions sections in several branches. The owner instruction and this policy govern; replace those old installation gates with a link to this policy when integrating, rather than resurrecting them. No existing PR head is changed by this focused documentation branch.
- Retain verified cloud-side export/rollback requirements for separately approved production retirement/deletion. They are not permission or a requirement to export iPhone app data to the Mac. No production retention, schemas, receipts, audio cleanup or local-store behavior changed here.
- Verification for this change is a documentation/source audit and link/diff consistency checks, not a new build, cloud restore proof, phone acceptance test or full backup. No new phone backup was made and no existing backup was opened, removed or altered.
