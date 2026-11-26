# Privacy, retention and backup

**Document purpose:** Defines actual app-managed backup coverage, local protection, retention, and recovery limitations. Use it to assess data risk; it does not promise full device-loss recovery or replace the device-update policy.

Current development-install rules are in [Device-update policy](DEVICE_UPDATE_POLICY.md): no new phone-to-Mac snapshots; preserve existing backups and explicitly flag gaps in Supabase coverage. Historical backup/retirement evidence below is retained, not a recurring install requirement.

Current coverage and remaining limits are recorded below. Compact storage and restore holds are integrated; old build-5 and candidate evidence is historical. Current delivery is owned by [Status](STATUS.md#current-delivery-baseline). Neither this review nor a passing synthetic test establishes complete device-loss recovery or physical file protection. [Current stage evidence](VERIFICATION.md), [remaining goal](LATEST_BUILD_REVIEW.md).

## Account privacy on this phone

The product requires a private journal for each user. Current cloud reads/writes are account-scoped and a retained local store cannot attach to a different account. The account-entry candidate now hides journal screens and wake-up editing/writes after explicit sign-out while preserving the retained store. Automatic configuration cannot clear a persistent sign-out; explicit successful sign-in is required. Same-account cached SDK identity plus the bound-store marker and remembered service choice supports returning offline access. Declining combined AI/cloud consent permits local journaling without new AI dispatch or cloud uploads. The local store binds at first admitted account access, independently of backup consent. A different account is refused; full same-phone account switching is not implemented. These are candidate source/local checks, not installed-phone acceptance. [Required behavior](../REQUIREMENTS.md#accounts-and-privacy) and [remaining release checks](STATUS.md#customer-sign-in-flow) distinguish that requirement from the current implementation.

## Offline voice notes

Offline recordings use their own protected local CAF directory. The current queue retains audio after transcription and on failure. The finished journal text participates in ordinary approved journal backup. Supabase restoration does not restore these recordings or pending offline jobs.

## Actual retention

The November 8 owner clarification defines two days as a cleanup schedule, not a minimum recording age. Local transcripts remain retained; no automatic 30-day eviction is implemented.

- New full-transcript managed audio becomes eligible after the matching organized journal/receipt is confirmed in Supabase and recorded locally, or after the initial transcription and two retries fail. Raw cloud acknowledgment alone is insufficient. Cleanup runs every two days when the app executes, not at a guaranteed background time.
- Pending work and unmanaged historical recordings remain held. Only audio is deleted; original captions, appended recovery, journal, result and retry evidence remain. Existing old source-choice records retain their compatibility protections. [Active contract](INTERRUPTION_RECOVERY.md).
- Local transcripts, receipts, journals and outboxes have no age-based eviction. Cloud/account deletion and cross-device deletion propagation remain separate work. No actual phone recording or production row was removed in this implementation.
- File removal is ordinary filesystem unlink, not a verified secure overwrite of flash, backups or other copies. Deleting cloud/account data or propagating deletions across devices is not implemented by this stage.

## Local hardening implemented here

`ProtectedAudioFile` creates new audio files with owner-only 0600 permissions and explicitly requests `completeUntilFirstUserAuthentication` before any input tap writes speech. New directories request 0700 and that class. Existing occupied paths and direct symlink directories/files are refused rather than truncated. The mounted live path and retained native recorder reuse it. If setting metadata/protection attributes fails, capture does not receive a file writer. A newly created empty file may remain on failure, intentionally preserving data. Existing audio, SQLite files and directories are not retroactively reclassified or wiped.

This class is chosen to allow an already-unlocked device to continue capture and reopen stopped audio through subsequent screen locks; it is not a requirement to unlock on every read. [Apple's definition](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication). Simulator tests observe the requested class and real POSIX permissions, but Simulator does not report an iOS protection attribute. Actual protected-file/lock/reboot behavior requires a phone/passcode test. There is no custom application-level encryption or end-to-end encryption claim.

The audio-recovery ledger now commits a copied record array atomically before changing memory. Failed registration, stop or source-choice writes cannot leave an unsaved resolved decision eligible for expiry. Existing unreadable evidence stays held. Historical source selection uses a recoverable multi-write intent/SQL-hold/confirmation protocol; projected candidates cannot silently release organization or expiry, and Keep existing restores the pre-intent source. [Historical cross-store protocol and limits](history/2026-11-08-interruption_recovery.md#recoverable-source-choice-journal). Cleanup also refuses nonregular files and direct symlink cleanup directories. Audio unlink and the subsequent ledger write are separate filesystem operations: if marking expiry fails after unlink, the error is visible and a later retry reconciles the missing file; this is not a transactional filesystem/data-store guarantee.

Existing stores are reused: local caption/outbox files request protection until first authentication; recovery/profile/usage JSON request protection unless open. SwiftData store/WAL/SHM, existing file classes, inherited directory policy and background relaunch behavior have not been inspected on the phone. No guarantee covers every existing file. OpenAI/Sheets secrets use the app's existing Keychain services; new items request AfterFirstUnlockThisDeviceOnly. The pinned Supabase SDK uses its separate Keychain namespace and requests AfterFirstUnlock, not the app's ThisDeviceOnly setting. Existing Keychain item attributes were not read or migrated. Credentials were not inspected or changed.

## Backup coverage

| Data | App-managed Supabase coverage | Restoration limit |
| --- | --- | --- |
| Dated journal fields, literal times, rating, original date/day identity | Approved journal snapshots | Missing-only restore; conflicting local content is held, not overwritten |
| AI findings | Four pillars: health, wealth, mood, time | Legacy pattern/helped/hurt/next-action fields are not covered |
| Both speakers' ordered raw dialogue, timing/uncertainty and final contribution JSON/user words | Compact `session_conversations` and completed `session_contributions` after approved acknowledgment; retained current tables are readable; retired legacy cloud tables are not queried | Original per-caption evidence/audio remain local; confirmed recovered words can be retained in completed user contribution receipts |
| Active session checkpoints | One cloud row per session; local outbox retains unacknowledged changes | Blank restore without a final receipt is explicitly held for organization review; a raw checkpoint is not proof of completed journal processing |
| Raw live/native audio and recovery attempt/choice history | Not included | No cloud acoustic recovery; completed contribution receipts can preserve selected recovered words, but do not reconstruct the full decision ledger |
| Unfinished organization proposals/diagnostics and native draft checkpoint | Not included | Final receipts are covered; local partial evidence may be lost. Unknown compact restores and known partial-ledger gaps stay held instead of blindly appending again |
| Failed-caption retry journal and unconfirmed in-memory pieces | Not included | Only acknowledged assembled session text is independently available from cloud; pending/volatile source pieces may remain phone-only |
| Accepted profile statements, corrections/dismissals, source links and sharing choices | Included after approved Supabase acknowledgement | Conflict-strict restore; source status revalidated; no automatic cross-device merge |
| Profile scan/timing caches, unreviewed suggestions and content-free usage ledger | Not included | Rebuilt where possible; usage history stays local |
| App technical diagnostics | Not included; no remote upload route | New rolling local metadata files are excluded from automatic OS backup; explicit trusted Mac/container copies can include them. [Controls and limits](DIAGNOSTICS.md). |
| API credentials and local upload receipts/approval flags | Not journal backup rows | Authentication/configuration must be established; an acknowledgement cache alone is not an independent backup |

Google Sheets client sync is retired; prior external copies and deployments are not deleted. iOS-managed device backups may include app files under OS policy; this app does not set a blanket exclusion or verify those backups. App-managed “audio stays local” does not promise the OS has never backed up the container. Supabase project backups/PITR, plan entitlement, separate exports and device-loss restore were not newly checked or provisioned. No fresh phone/container backup or production record reconciliation was performed in this stage.

## Owner boundary and repair

Existing cloud owner allowlist/RLS, explicit initial preview approval, local-owner binding and generation-scoped readers remain. Signing out clears cloud previews/session views but deliberately leaves the phone journal accessible; this is not an app lock or a local multi-user vault. The profile independently withholds another owner's local archive.

The review reproduced a cached-restore gap after a direct SDK account change. Restore previews now retain their owner/generation scope, and the actual SDK session is checked before applying a preview. An owner mismatch clears cached owner views/previews; local rows and the established local-owner binding remain. Acceptance rechecks SDK identity around the owner RPC and clears stale views on account replacement/denial. Approval and ordinary backup batches also check SDK ownership, with post-response checks before saving receipts; the staged checkpoint callback rechecks afterward as well. A held-response fixture verifies that a changed owner cannot record the late acknowledgement under either account; a stale callback also cannot clear a newer independently verified owner generation.

These are request/operation-boundary checks using the existing SDK, not a new immutable-token transport. A true simultaneous SDK account switch inside HTTP authentication adaptation, backend authorization, token revocation, server concurrency and a separate physical-device restore remain acceptance gates. The app's normal Auth UI operations are serialized while backup is busy. No RLS/grants/server function/project setting or credential changed, and URLProtocol fixtures do not establish fresh hosted RLS correctness.

## Remaining work before retention activation

Verify a fresh independent complete cloud copy and restore of the exact source data, plus partial/pending/recovery state policy; verify compact-source restore and any historical-source retirement; check phone lock/unlock/reboot/file attributes and interrupted capture/recovery; validate hosted account isolation and concurrent auth dispatch; resolve backup coverage gaps or explicitly retain those local sources. Only then propose an exact scoped 30-day cleanup/migration with recovery and action-time deletion approval. No full device-loss, acoustic recovery, encryption or permanent-erasure guarantee is made. [Status](STATUS.md), [verification](VERIFICATION.md#privacy-and-backup-local-hardening-november-6).

Recovery decision ledgers remain local-only. Restoring a conversation with recovered words does not establish confirmation: historical recall omits that bare projection and requires validated completed contribution evidence, holding matching candidate receipts when the backup carries the source-choice hold. No transcript fallback or backup format change was introduced. Existing structured journal fields remain independently saved evidence.

New caption retry JSON requests protection until first authentication, owner-only new-directory/file permissions and atomic replacement; explicit test directories remain isolated. It stores both speakers' raw text privately and only after a legacy save failure, with later pending pieces journaled before replay. Matching confirmed entries are retired after independent durable readback; no transcript row or original recording is removed. Corrupt/changed files remain intact, and pending/unreadable caption sources hold audio expiry. Failed journal writes may leave an in-memory copy only; the UI warns to keep the app open and retry, rather than claiming durable capture. Locked-phone behavior and performance are unverified.

The approved profile decision backup preserves user choices, not the whole local archive. [Exact payload, permissions, conflict handling and rollout](PROFILE_BACKUP.md). This does not extend cloud coverage to audio or unfinished recovery ledgers.
