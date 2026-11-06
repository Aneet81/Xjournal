# Privacy, retention and backup — local staged review

This stage hardens existing paths; it does not deploy, install, prune transcripts or remove existing recordings. Source and synthetic tests establish the behavior below. Physical protection, recovery completeness and a fresh hosted backup are not established by this review.

## Actual retention

The owner requested two days of audio fallback and liked the proposed 30-day local transcript window (November 5 trusted conversation). The subsequent recovery design retains unresolved evidence rather than inventing certainty.

- Newly enrolled live recordings become eligible for expiry 48 hours after a recorded stop only when recovery is resolved and the conversation is applied to the journal. Cleanup is foreground/best effort, not an exact timer. Acknowledged cloud text is not proof all acoustic speech was captured, and is not an early-audio-deletion trigger.
- Legacy/nonenrolled audio, unfinished recognition, unreviewed candidates and unapplied journals stay held; overdue holds are visible. The older native/card recorder files are not enrolled by the live policy. An expired file cannot be retranscribed. The expiry ledger and caption/recovery text remain.
- Local transcripts, receipts, journals and pending outboxes currently have **no age-based eviction**. The 30-day recent-phone-copy intent is not implemented as a deletion job. Safe removal of older text still needs independent complete owner-scoped cloud readback, reader/restore/cutover acceptance, unresolved-work holds, and exact deletion scope approval. The authoritative daily capture remains staged/default off; old production daily rows still depend on fragments. No new retention/delete switch is activated here.
- File removal is ordinary filesystem unlink, not a verified secure overwrite of flash, backups or other copies. Deleting cloud/account data or propagating deletions across devices is not implemented by this stage.

## Local hardening implemented here

`ProtectedAudioFile` creates new audio files with owner-only 0600 permissions and explicitly requests `completeUntilFirstUserAuthentication` before any input tap writes speech. New directories request 0700 and that class. Existing occupied paths and direct symlink directories/files are refused rather than truncated. The mounted live path and retained native recorder reuse it. If setting metadata/protection attributes fails, capture does not receive a file writer. A newly created empty file may remain on failure, intentionally preserving data. Existing audio, SQLite files and directories are not retroactively reclassified or wiped.

This class is chosen to allow an already-unlocked device to continue capture and reopen stopped audio through subsequent screen locks; it is not a requirement to unlock on every read. [Apple's definition](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication). Simulator tests observe the requested class and real POSIX permissions, but Simulator does not report an iOS protection attribute. Actual protected-file/lock/reboot behavior requires a phone/passcode test. There is no custom application-level encryption or end-to-end encryption claim.

The audio-recovery ledger now commits a copied record array atomically before changing memory. Failed registration, stop or source-choice writes cannot leave an unsaved resolved decision eligible for expiry. Existing unreadable evidence stays held. Source selection now uses a recoverable multi-write intent/SQL-hold/confirmation protocol; projected candidates cannot silently release organization or expiry, and Keep existing restores the pre-intent source. [Cross-store protocol and limits](INTERRUPTION_RECOVERY.md#recoverable-source-choice-journal). Cleanup also refuses nonregular files and direct symlink cleanup directories. Audio unlink and the subsequent ledger write are separate filesystem operations: if marking expiry fails after unlink, the error is visible and a later retry reconciles the missing file; this is not a transactional filesystem/data-store guarantee.

Existing stores are reused: staged captions request protection until first authentication; recovery/profile/usage JSON request protection unless open. SwiftData store/WAL/SHM, existing file classes, inherited directory policy and background relaunch behavior have not been inspected on the phone. No guarantee covers every existing file. OpenAI/Sheets secrets use the app's existing Keychain services; new items request AfterFirstUnlockThisDeviceOnly. The pinned Supabase SDK uses its separate Keychain namespace and requests AfterFirstUnlock, not the app's ThisDeviceOnly setting. Existing Keychain item attributes were not read or migrated. Credentials were not inspected or changed.

## Backup coverage

| Data | App-managed Supabase coverage | Restoration limit |
| --- | --- | --- |
| Dated journal fields, literal times, rating, original date/day identity | Approved journal snapshots | Missing-only restore; conflicting local content is held, not overwritten |
| AI findings | Four pillars: health, wealth, mood, time | Legacy pattern/helped/hurt/next-action fields are not covered |
| Real journal conversation metadata, both speakers' fragments/timing, accepted recovered user text, final contribution JSON/user words | Original snapshot tables after approved acknowledged upload | Audio name/files deliberately absent; incomplete/unacknowledged changes can remain phone-only |
| Authoritative turn checkpoints | Existing opt-in/default-off staged path | Server repair, cutover and physical restore acceptance still pending; do not infer every pending phone piece has uploaded |
| Raw live/native audio and recovery attempt/choice history | Not included | No cloud acoustic recovery; only accepted recovered words use the existing conversation field |
| Unfinished organization proposals/diagnostics and native draft checkpoint | Not included | Final receipts are covered, but a lost phone may lose partial application/retry evidence |
| Personal profile, corrections/dismissals and scan cursor history; content-free usage ledger | Not included | Local-only feature archives; no cross-device profile/usage recovery |
| API credentials and local upload receipts/approval flags | Not journal backup rows | Authentication/configuration must be established; an acknowledgement cache alone is not an independent backup |

Google Sheets is a separate journal-only mirror and remains owner-paused; it is not a transcript/audio/profile backup. iOS-managed device backups may include app files under OS policy; this app does not set a blanket exclusion or verify those backups. App-managed “audio stays local” does not promise the OS has never backed up the container. Supabase project backups/PITR, plan entitlement, separate exports and device-loss restore were not newly checked or provisioned. No fresh phone/container backup or production record reconciliation was performed in this stage.

## Owner boundary and repair

Existing cloud owner allowlist/RLS, explicit initial preview approval, local-owner binding and generation-scoped readers remain. Signing out clears cloud previews/session views but deliberately leaves the phone journal accessible; this is not an app lock or a local multi-user vault. The profile independently withholds another owner's local archive.

The review reproduced a cached-restore gap after a direct SDK account change. Restore previews now retain their owner/generation scope, and the actual SDK session is checked before applying a preview. An owner mismatch clears cached owner views/previews; local rows and the established local-owner binding remain. Acceptance rechecks SDK identity around the owner RPC and clears stale views on account replacement/denial. Approval and ordinary backup batches also check SDK ownership, with post-response checks before saving receipts; the staged checkpoint callback rechecks afterward as well. A held-response fixture verifies that a changed owner cannot record the late acknowledgement under either account; a stale callback also cannot clear a newer independently verified owner generation.

These are request/operation-boundary checks using the existing SDK, not a new immutable-token transport. A true simultaneous SDK account switch inside HTTP authentication adaptation, backend authorization, token revocation, server concurrency and a separate physical-device restore remain acceptance gates. The app's normal Auth UI operations are serialized while backup is busy. No RLS/grants/server function/project setting or credential changed, and URLProtocol fixtures do not establish fresh hosted RLS correctness.

## Remaining work before retention activation

Verify a fresh independent complete cloud copy and restore of the exact source data, plus partial/pending/recovery state policy; finish safe daily-source cutover; check phone lock/unlock/reboot/file attributes and interrupted capture/recovery; validate hosted account isolation and concurrent auth dispatch; resolve backup coverage gaps or explicitly retain those local sources. Only then propose an exact scoped 30-day cleanup/migration with recovery and action-time deletion approval. No full device-loss, acoustic recovery, encryption or permanent-erasure guarantee is made. [Status](STATUS.md), [verification](VERIFICATION.md#privacy-and-backup-local-hardening-november-6).

Recovery decision ledgers remain local-only. Restoring a conversation with recovered words does not establish confirmation: historical recall omits that bare projection and requires validated completed contribution evidence, holding matching candidate receipts when the backup carries the source-choice hold. No transcript fallback or backup format change was introduced. Existing structured journal fields remain independently saved evidence.
