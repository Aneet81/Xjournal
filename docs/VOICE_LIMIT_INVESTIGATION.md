# Voice allowance and shutdown investigation

**Document purpose:** Stage-four evidence and recommendations for the real call reporting634 seconds against600 reserved. Retest authorization is paused at the owner's request. This investigation changes only tests/documentation: no limits, runtime fixes, holds, deployment, pilot activation or paid request. [Status](STATUS.md#responses-voice-pilot-preparation) owns delivery.

## Historical timing and what it establishes

Read-only hosted call/reservation metadata and bounded Supabase request logs were compared with the existing private before-image and current code. No journal/transcript/audio contents or credentials were needed. Times below are December4 UTC (the call occurred late December3 in America/New_York).

| Evidence | UTC time | Meaning |
| --- | --- | --- |
| Native saved capture startedAt |03:44:50.206568| Phone capture clock; not provider start |
| begin_journal_call request log |03:44:52.414| Reservation/admission request, HTTP200 |
| Call created_at |03:44:52.436548| Database transaction creation time |
| Reservation start, derived from deadline minus600 |03:44:52.473185| Actual reserved window start |
| Provider association/open update requests |03:44:53.494 /03:44:53.772| Ordered setup path; log has no action payload |
| Last regular state/touch requests |03:54:50.590 /.628| Ordinary supervision still communicating |
| update_journal_call request near close |03:54:52.346| HTTP200; action/call identity not present in request log |
| Reservation deadline |03:54:52.473185|600-second allowance boundary |
| record_journal_call_terminal request |03:54:52.862| Railway Node, service-role, HTTP200 |
| Stored closed/final heartbeat |03:54:52.866623| Final ledger commit timestamp;634 reported seconds |
| Native saved capture endedAt |03:54:53.641830| Interrupted capture;603.435262seconds on phone clock |

The final record was persisted600.430075seconds after creation and0.393438seconds after the reservation deadline. The terminal RPC path is reached by a session.closed receipt, rather than by merely sending session.close. Its persisted provider value is634, not a sum of interim updates. Backend SQL and native code replace cumulative snapshots; no summing defect was found. The stored controller is a primary supervisor, not a watchdog, although the ledger is not a full controller history.

**No34-second late shutdown is established.** The near-close update cannot establish whether the timer, client End, authority state or another close path initiated shutdown. Logs do not include the RPC action/body or provider send timestamp; call request logs lack per-call correlation, so surrounding requests support the timeline but cannot independently identify every operation. No retained raw provider creation timestamp, final-event reason/snapshot, exact send/receive timestamp or invoice was obtained. The provider-reported total differs from the server/phone wall clocks; the cause remains unresolved. Do not infer billing semantics, overlapping-audio accounting, rounding, provider defect or clock error from that difference. Keep634 counted and600 originally reserved.

OpenAI documents voice usage as cumulative seconds and requires the final session.closed value once. Its guidance does not explain this specific numerical discrepancy. [Usage and graceful close](https://developers.openai.com/api/docs/guides/live-conversations#usage-and-graceful-close), [actual usage](https://developers.openai.com/api/docs/guides/voice-latency-cost#monitor-actual-usage).

## Investigation verification — before fixes

`node --test server/live-gateway/*.test.mjs`:120passed,3opt-in integrations skipped, zero failures. Seven new synthetic fault probes exercise the actual supervisor: deadline closure preserving634; delayed/rejected closing database response; delayed send; missing/late terminal; simulated primary loss/watchdog takeover; delayed terminal within the acknowledgement wait. No network/provider calls in these probes. The first broad sandbox run could not bind loopback; rerun with local-listener permission passed. Report: `/private/tmp/voice-limit-backend-tests-authorized.log`.

`python3 scripts/test_voice_usage_reconciliation.py --disposable --binary-root /private/tmp/pr66-test-postgres/package/native`:19real PostgreSQL cases pass (13previous accounting cases plus6watchdog cases). Actual migration functions in a fresh cached-binary loopback cluster, synthetic users/rows, stopped afterward. Tests verify45-second eligibility, expired-but-fresh noneligibility, stale watchdog rejection, original provider adoption, usage refreshing expired closing calls, and same-host watchdog restart failure. The hosted watchdog function was read back and matches the relevant migration logic. Evidence: `/private/tmp/voice-hold-local-f8cmme2c`. Passing characterization tests demonstrate weaknesses; they do not mean those weaknesses are fixed. Existing real SQL/sideband integration checks are reused; opt-in skipped checks are not claimed rerun.

Independent read-only review confirmed the findings, distinguished the10-second database timeout from an unlimited wait, and identified both watchdog edge cases now reproduced against real PostgreSQL.

## Deployed behavior and remaining exposure

The primary arms an absolute reservation timer, so ordinary deadline closure does not wait for a phone pulse. Authority/watchdog loss also initiates closure; the independent service adopts stale calls and closes their existing provider without recreating a paid session. Missing final acknowledgement remains unknown and conservatively reserved. The final report is preserved honestly even if above reservation.

These are application controls, not a provider-enforced600-second billing cap:

- The closing database write is awaited before provider close. Normal service RPC timeout is10seconds, so a slow database can delay the first close attempt by that amount.
- The15-second final-acknowledgement timeout begins **after** closeSession/send and any fallback attach/send. Attach handshake has a5-second timeout, but there is no single deadline bounding the whole closure sequence or its send callback. Fifteen seconds is not a maximum shutdown duration.
- The watchdog polls every5seconds and requires a call heartbeat older45seconds. With one stale call, healthy dependencies and successful send, takeover normally occurs about45–50seconds after its last heartbeat, then database/attach/provider latency. That is an operational expectation, not a guaranteed upper bound; a queue of calls adds delay because adoption is one per tick.
- Usage updates refresh call heartbeat even after deadline/while closing. A stuck primary close plus continued usage can keep an expired call ineligible for watchdog takeover.
- After a watchdog restart with a new process ID in the same host group, the claimant cannot take its predecessor's stale call: the current distinct-host condition rejects it. This can leave an already-adopted call without a closer.

Concurrent service/database/provider failure, event-loop blockage, continuing usage refresh or the restart case means there is **no proven finite maximum overrun** supplied by these application controls. Provider behavior/limits may eventually terminate the session, but were not tested and must not be advertised as our bound. Even prompt wall-clock shutdown does not prove provider usage will equal reserved seconds, as this receipt shows.

## Investigation recommendation before another journal retest

Keep paid testing paused. Make a focused separately reviewed fix to initiate provider closure without waiting for the bookkeeping write, bound the whole send/reattach/finalization attempt, and let watchdog closure act on an expired call despite usage heartbeat freshness. Allow a restarted watchdog to recover its own failure-domain predecessor's calls while retaining cross-domain protection from an active primary and atomic claim ownership. Retain unknown outcomes, accurate usage, account isolation, watchdog independence and all existing limits; no blanket hold clearing or automatic paid replay.

Add minimal private metadata for close trigger, attempt/send/terminal timestamps and fixed final reason, without content/credentials, so a future approved call can distinguish control latency from provider measurement. Do not add raw event/body logging. If the numerical discrepancy must be resolved beyond existing receipts, a provider-side investigation needs the privately retained provider ID and timestamps, with separate permission before sending evidence externally.

At the investigation checkpoint these were recommendations only, not implemented fixes or a deployment request. The subsequent authorized local implementation is recorded below. Re-run the free fault/SQL checks after any approved implementation, including bounded timeout, cancellation, deadline takeover and watchdog restart recovery. Only then return to a separately approved two-prompt journal test. Stage-five acceptance/rollout remain separate.

## Shutdown and watchdog fixes

The owner subsequently authorized focused local implementation while keeping retest authorization paused, all limits unchanged and hosted actions prohibited. Current source sends provider close concurrently with the closing-state write. The existing15-second close timeout now covers the whole send/close-only reattach/finalization attempt, including the watchdog's initial attach. Expiry aborts pending control I/O; a late attachment is disposed without sending or installing a new monitor. Unconfirmed outcomes remain durably fenced; an unknown-state write is best effort and does not delay returning from the attempt. The original durable provider record remains recoverable even if this write fails. No replacement paid session is created.

Usage bookkeeping no longer blocks lifecycle-event consumption: it keeps at most one write in flight and coalesces the latest cumulative numeric snapshot. A received terminal fact clears pending usage and uses the existing immutable terminal persistence/retry path. Existing closed-row/claim guards reject obsolete usage/control writes. Confirmed terminal metadata survives transient persistence failure; graceful draining can still wait beyond the attempt timeout to save an already received fact. This is deliberate preservation, not permission to keep submitting provider work.

Independent review found the blocked-usage/terminal-queue race during this change. A deferred-write regression reproduced the risk and now passes after the nonblocking/coalesced writer fix. Final independent read-only review reports no remaining confirmed blocker.

The local [SQL replacement candidate](../server/live-gateway/sql/voice-shutdown-recovery.candidate.sql) changes only the existing service-only claim function. A fresh independent watchdog can claim an expired primary call without waiting for its heartbeat to age, even if usage continues. Before expiry the existing45-second rule remains. A restarted watchdog may reclaim a stale predecessor call in its own domain only if the predecessor service heartbeat is also older30seconds. It cannot steal a fresh watchdog-held expired call or bypass the distinct-domain requirement for a primary. Atomic row locking/skip-locked selection and a new claim token fence old controller updates. No tables, persistent tool state, credentials, grants, RLS, allowance policy or counters are added/changed. This existing function must change because heartbeat-only eligibility and same-domain predecessor exclusion are database-owned conditions; JavaScript alone cannot safely override them.

The [function-only rollback candidate](../server/live-gateway/sql/voice-shutdown-recovery.rollback.sql) restores the original eligibility function without changing usage or limits. The original SQL files remain reviewed templates; identical canonical forward/rollback/reapply migrations are now recorded in hosted history. The owner-approved deployment of exact454cc0b and effective function reapply are complete. [Actual delivery and the initial rollback](VOICE_SHUTDOWN_ROLLOUT_PLAN.md#execution-result) record exact versions, checks and the prolonged first maintenance pause. Keep pilot selection disabled. Rollback requires the usual reviewed service drain; restoring old function eligibility reintroduces the documented gaps and must never misstate or clear usage/holds.

Free verification:124backend tests pass,3opt-in integrations skipped;29actual local PostgreSQL cases pass, including baseline reproductions, fixed eligibility, unchanged limit/reservation rows, competing connections/skip-locked claims, obsolete-claim rejection and exact function rollback. Final backend report: `/private/tmp/voice-shutdown-fixed-final-backend.log`; stopped disposable PostgreSQL proof: `/private/tmp/voice-hold-local-d1i7hida`. Existing account/retrieval checks are reused; no phone, hosted migration/deployment, paid inference or real provider shutdown test occurred. Documentation checks and review cover Status, Supabase, durable supervision, pilot/retest plans and gateway README as connected contracts.

These deployed fixes bound a close attempt while its process/event loop runs; they do not guarantee a provider billing cap or finite termination during simultaneous dependency outages. Deadline-aware takeover removes the identified fresh-heartbeat blind spot, but polling, queued calls, network/provider response and outages still add time. Idle hosted readiness and actual file identity now pass; real provider deadline/takeover behavior still needs a future separately approved call. The historical634-second measurement remains unresolved and accurately preserved. Optional new private close-timing diagnostics from the investigation recommendation are deferred; no content logging was added. Retest and stage five remain held.

## Prepared hosted action scope

The owner requested [an exact migration/deployment and rollback plan](VOICE_SHUTDOWN_ROLLOUT_PLAN.md). It pins454cc0b, changes only the existing watchdog claim function, and keeps the retest paused. The exact scope was subsequently approved and executed with an initial rollback and successful explicit-commit retry. [Execution result](VOICE_SHUTDOWN_ROLLOUT_PLAN.md#execution-result).
