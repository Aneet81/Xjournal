# Interrupted-call recovery

**Document purpose:** Explains current interrupted-capture transcription, append-once recovery, retry persistence, and conditional audio cleanup. Historical source-choice behavior is retained in History for compatibility, not applied to every new session.

## Current local workflow

Normal End uses live captions. An interrupted or failed capture uses the existing on-device microphone transcriber after capture stops. Its result is appended unchanged once to the live script, without a recovery heading, mismatch gate, fuzzy merge or semantic deduplication. Existing saved candidates are reused instead of discarded. Repeated words remain. The approved optional `recoveryStartUTF8` position sits outside transcript text so restoration attributes the appended tail to the user; the organizer receives only the script.

Recognition has an initial attempt and two retries. Only actual transcription failures count; cancellation or a failed result-ledger write does not. Attempts/results have durable operation identity, survive relaunch and reject stale callbacks. A background assertion is bounded; suspension defers work to later execution. Empty sessions with no text or audio are recorded as empty. A failed/exhausted recovery does not invent speech; retained captions can proceed after three failures.

The whole microphone recording may repeat live words or include speaker echo. Appending it intentionally does not promise gap-only recovery, acoustic completeness or semantic deduplication. Older already-organized/history records retain their compatibility source-choice protocol; new full-transcript sessions do not present mismatch approval controls. [Historical protocol](history/2026-11-08-interruption_recovery.md).

## Audio cleanup

Cleanup is scheduled every two days when the app executes, not a two-day minimum age or guaranteed background timer. Only enrolled, managed new-workflow audio is eligible. Success requires the matching organized journal and session receipt to be acknowledged by Supabase and that confirmation saved locally. Alternatively, three actual transcription failures make its audio eligible independently of organization/cloud failure. Pending unresolved work remains held. Only audio is removed; transcript, journal and minimal retry/result records remain.

Old unmanaged recordings and ambiguous paths are excluded. No existing phone recording was deleted in this implementation. Before installation, follow the [device-update coverage/risk preflight](DEVICE_UPDATE_POLICY.md), verify idle/settled state and notify the owner; do not create a phone-to-Mac snapshot. The local ledger, recorded audio and unfinished provider result are not all cloud-restorable.

## Evidence and limits

[Verification](VERIFICATION.md) records synthetic interruption/relaunch, operation replay, partial failure, successful/failed acknowledgment and cleanup-cadence tests. Physical recognition accuracy/assets, echo, real suspension and power loss remain unverified. GPT voice streaming/playback is unchanged; no system reader was added.
