# Reconciled server checkpoint recovery

**Document purpose:** Preserves the earlier daily-v2 server-copy discovery and reviewed acceptance protocol used by retained compatibility paths. Its old cloud tables and activation assumptions are not the current schema-4 upload or production repair procedure.

Local staged implementation only; new capture remains off by default under the durable local canary control; retained outboxes load even when it is off. No production deployment, installation, schema migration or deletion was performed. [Status](STATUS.md) records the current gate; [verification](VERIFICATION.md#server-checkpoint-recovery-november-6) separates local proof from hosted/physical acceptance.

Historical scope: the original body records its named source stage. Later schema-4 capture, approved legacy cloud retirement, profile-decision backup, and PR #30 ownership changes supersede relevant defaults and pending-work claims. Consult [current architecture](ARCHITECTURE.md) and [delivery status](STATUS.md#current-delivery-baseline) before acting; this record does not authorize old migrations, backup copies, or repeated work.

## Discovery and quarantine

SupabaseBackup inspects every closed staged checkpoint, including records with no pending upload. Reads use the current authenticated owner/generation. A lightweight daily-row revision head reuses a transient cached body when unchanged; manual checking, acceptance and a new process read fresh bodies. This uses existing SELECT access, with no new RPC/schema or paid service.

The serialized capture uploader inspects before choosing closed uploads. Changed server copies are validated using the same native source decoder: exact prior proof strings/hashes, event IDs, sequence, timing, speaker and all non-derived session metadata must survive. Derived speaker runs may regroup. Later candidates must also preserve every previously observed valid closed source, including accepted server-only captions. A changed payload at the same revision is held.

A known stale request is quarantined immediately and durably. Missing server evidence after acknowledgment, acceptance or observation does not release it for replay. A genuinely new, never-observed upload may proceed normally. Network unavailability blocks those closed cloud uploads but is not evidence of new speech; existing local organization can remain offline. Ordinary identical frozen lost-receipt requests still replay idempotently without a recovery prompt. A concurrently requested End drains through the same uploader, even during manual read-only discovery; manual discovery alone never authorizes an upload.

## Explicit acceptance preserves both versions

Settings → Supabase → Conversation saving · staged offers **Check cloud conversation copies**, added-caption previews and **Keep reviewed cloud recovery copy**. The count/preview is relative to the original phone version. Assistant text retains unverified-hearing status; it is not a claim that audio was heard or deltas are complete sentences.

Acceptance requires another authenticated fresh read, the exact reviewed server copy, unchanged local/frozen facts, the same owner, healthy storage and an idle uploader. An atomic local save records a separate accepted pointer. Original session, local pieces, conflicting pieces, frozen in-flight request and original acknowledgment fields remain intact; the original acknowledgment is never inflated to the server revision. Validated server copies are retained separately. Only effective source reads switch to the accepted lineage, and the superseded original request cannot upload after retry or relaunch.

The JSON archive gains optional local-only fields while retaining its version and backward decoding. No SwiftData model/schema changed. Reload validates the accepted digest and its source lineage; a valid-looking foreign/mismatched copy cannot become effective. Unreadable archives remain on disk and block source processing rather than falling back to organizing a potentially incomplete older source.

## Phone source projection is separate

After acceptance, the coordinator explicitly attempts source-preserving projection. Matching existing captions remain unchanged, and missing validated pieces append by stable event identity. Repetition with a different event ID is retained. No journal extraction/reflection reruns merely because a server copy was accepted.

Already organized/partially checkpointed conversations and an explicitly selected recovered-audio source remain held if new captions would change their source. Their old journal, receipt and chosen text remain intact, while the cloud recovery copy is available offline for review. A failed phone save retains the accepted copy and pending projection for explicit retry. The UI does not claim complete phone-source reconciliation just because an accepted pointer was saved. Known unaccepted, missing or conflicting server evidence blocks new organization of that session.

## Limits and rollback

Discovery runs through existing foreground/active-talk/manual sync opportunities; iOS background timing is not guaranteed. There is no transaction spanning cloud repair and phone processing. An offline/unobserved repair may be discovered after a journal was already organized; that source stays held for review. General journal conflicts and human choices are not automatically merged.

Hosted owner/SDK/concurrent-client checks, signing and physical interruption/offline/relaunch/restore checks remain gates. Installation uses the [device-update policy](DEVICE_UPDATE_POLICY.md), not a fresh phone-to-Mac backup. Before cutover, old writers still need a verified cutoff and historical reconciliation. Keep all source rows, local copies and backups. Pausing checkpoint uploads or disabling new capture in this implementation preserves readable local evidence; clearing retries/acknowledgments to force an old upload is not a recovery path.

## Acceptance racing a later repair

A controlled real-SDK test holds an actual revision-N read response, commits N+1, then permits phone acceptance of N. A subsequent ordinary inspection discovers N+1 and preserves it as a new review candidate alongside the original phone copy and accepted N, including after relaunch. Existing organized/recovered-source choices stay held; no stale upload or implicit pointer advance occurs. This confirms eventual discovery after a fresh-read race, not atomic cloud/phone acceptance. [Evidence](VERIFICATION.md#controlled-acceptance-read-race-november-6).
