# Durable profile decisions

**Document purpose:** Defines the cloud-backed subset of profile decisions, owner/revision checks, and conflict-strict restoration. Derived caches and unfinished recovery remain outside this backup contract.

The owner explicitly approved backing up accepted profile statements, corrections, dismissals, source references and sharing choices to the existing XJournal Supabase project. Initial automatic approval review rejected the transport wiring for lack of this specific data/destination authorization; it was applied only after the explicit approval. No new provider, credential, model call, paid service or remote diagnostic transport is introduced.

## Stored data and controls

`PersonalProfileStore.DecisionBackup` version 1 contains the bound owner, accepted/dismissed/explicitly restored items, original source links/quotes/fingerprints, accepted wording, acknowledgement of reviewed differences, automatic-report correction/dismissal overrides, and the two sharing choices. It omits unreviewed suggestions, scan cursors, processed-day caches, timing indexes and usage/technical logs. Local editor revisions and observed source-status caches are normalized and rebuilt; they do not cause needless cloud versions. A cached encoded record is reused when decisions are unchanged.

`profile_decisions` has one fixed `profile` key per owner, a 1 MiB JSON limit, stable owner identity, RLS plus the existing journal-owner allowlist, and SELECT/INSERT/UPDATE only for authenticated clients. Anonymous access and direct client deletion/truncation are denied. Top-level fields/types are constrained; extra cache fields are rejected. The app validates the typed payload and source identities before restoration. This is private account storage, not end-to-end encryption from project administrators.

The existing `sync_journal_records` owner-serialized compare-and-swap path accepts this additional table. Exact retries return the existing revision; stale different payloads fail. A trigger also refuses direct updates that fail to advance the current revision by exactly one. Profile writes are a separate final batch so a profile conflict cannot roll back an already saved journal. An older acknowledged payload cannot acknowledge a choice made while its request was pending.

Settings → Personal profile offers backup and restore using the existing signed-in account and global backup approval/pause. A device-only profile still needs the existing explicit account-link action; another account's archive is held. No first-upload approval is silently granted. No eviction or profile deletion is added.

## Restoration and limits

Blank or identical local decisions can restore atomically. Different local/cloud choices stay intact and produce a visible conflict; there is no last-writer-wins merge or force-replacement UI. Profile-only restore is independent of unrelated journal conflicts. General restore validates profile choices before restoring journal sources, then writes the protected profile file and finally saves acknowledgements. SwiftData and the profile file are separate stores: if the latter write fails, the preview/receipt remains pending; repeating missing-only journal restore safely retries it. Local failure/reopen/replay and actual SDK checks are recorded in Verification.

Source evidence is revalidated before Talk. A missing journal source does not turn a restored acceptance into a verified fact. New local changes are backed up on the existing best-effort foreground sync; there is no continuous background guarantee or automatic pull/merge on every launch. Unsynchronized choices remain vulnerable to device loss. Unfinished organization/audio-recovery ledgers remain local; raw compact restores lacking completion evidence keep their explicit organization hold.

## Rollout and rollback

Verified production migration: `20261107173748_profile_decision_backup.sql`. It creates only the new table/trigger/owner policies and extends the existing sync function's table allowlist. It does not rewrite or delete existing rows, change Auth settings, modify legacy grants or enable remote logs. Local migration rollback restores the original function/ACLs and leaves no new table. Hosted rollback checks and existing-data fingerprints pass; build 9 is installed. There were no explicit phone decisions to upload at acceptance, so real personal-choice upload/restore remains physically unverified. Detailed rollout evidence is owned by [Status](STATUS.md) and [Verification](VERIFICATION.md).

After deployment, a safe operational rollback can restore the previous sync allowlist to pause new profile writes while retaining the profile table, all saved choices and SELECT access. Do not drop a populated profile table as a rollback. Local originals and independently verified device backups remain separate recovery sources. Old app binaries are not required.
