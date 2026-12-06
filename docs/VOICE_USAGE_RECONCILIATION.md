# Reviewed real-usage reconciliation

**Document purpose:** Defines the concrete sensitive approval needed to resolve the real-usage hold blocking the stage-four retest, its accounting change, local verification and rollback. The owner explicitly approved this scope; the canonical migration and single-record reconciliation are now applied. [Current delivery](STATUS.md#responses-voice-pilot-preparation).

## Finding and boundary

The held record is not a disposable synthetic fixture. It has a real Live provider identifier, a non-synthetic account, an existing saved app conversation and a backend terminal receipt. Request metadata shows the server's normal Node client recording closure at03:54:52UTC on December4, alongside checkpoint uploads from SELF TALK build69. No journal text or recording was inspected. The app capture spans about603 seconds; provider-reported usage is634 seconds against600 reserved. This difference does not establish its cause or a billing invoice; do not replace provider usage with wall-clock duration.

Existing policy sets a global hold for overgrant/conflicting final usage. The database also restricts `used_seconds` to the original reservation; therefore simply writing634 against600 fails. Relabeling the call as a fixture, raising its original reservation, recording only600 or bypassing the global guard would misstate the facts or weaken protections. The owner authorized test-only obstacle handling and reserved sensitive changes for approval. The owner subsequently supplied explicit real-account/schema approval.

## Exact approved changes

1. Applied the reviewed [constraint candidate](../server/live-gateway/sql/voice-usage-overrun-constraint.candidate.sql) as [canonical migration20261204155529](../supabase/migrations/20261204155529_voice_usage_overrun_accounting.sql). Replace only the reservation CHECK `(used_seconds >= 0 AND used_seconds <= reserved_seconds)` with `used_seconds >= 0`. Integer type/nullability and every other constraint, key, RLS policy, grant and relationship remain. This schema-wide accounting relaxation allows an operator to record a genuine overrun; it does not grant extra call time or change admission/settlement functions. Its exact-old-schema assertion rejects drift. Normal service/client roles still cannot directly update reservation rows.
2. Executed the [single-record reconciliation candidate](../server/live-gateway/sql/voice-usage-reconcile.candidate.sql) using the reviewed private owner/Talk/reservation/provider/deadline/day snapshot. Preserve the original600 reservation, deadline, provider-reported634 seconds, closed/final state and every unrelated record. Atomically set only that reservation's `used_seconds=634` and clear only that call's reviewed `voice_budget_hold`. Missing/mismatched owner, record, provider, deadline, day, final usage or hold state aborts the transaction. Before-state and exact private parameters stay outside Git. Record the operator resolution in the delivery evidence; do not delete history or reset quotas.

Both use the existing privacy-shared → global-budget lock order; reconciliation acquires its locks inside the DO statement before row locks. No new stored function, tool, exception account, table, persistent tool state, provider request or service dependency is introduced. Schema application and record resolution are separate operations: if the second's snapshot guard rejects, the hold remains and testing stops. Do not silently relax its guard.

The original account remains over its600-second daily allowance and cannot obtain another reservation that UTC day. Shared accounting deducts the full634, retaining the18,000-second shared limit. Other users retain their ordinary limits; any other hold continues to deny reservations. Existing supervisor/watchdog bounds and future overrun/conflicting-usage guards remain unchanged.

A repeated634 terminal report still reasserts the hold under the unchanged conservative policy. This resolution deliberately does not introduce a lasting exception or suppress future evidence. Investigate any recurrence rather than automatically repeating reconciliation. The reason for the usage/wall-clock difference remains a separate investigation; resolving a confirmed closed call's ledger does not claim it fixed.

## Local verification and review

Run the new synthetic-only gate using already cached native PostgreSQL/libpq:

```sh
python3 scripts/test_voice_usage_reconciliation.py --disposable \
  --binary-root /private/tmp/pr66-test-postgres/package/native
```

Thirteen actual PostgreSQL cases pass: original constraint rejects634/600; absent/unexpected constraints reject migration without alteration; wrong owner/reservation and changed terminal snapshot abort; exact resolution preserves original fields/other user; global math charges634; unrelated holds still block; negative usage stays invalid; exhausted owner stays denied and other owner receives only remaining allowance; repeated reconciliation cannot double-count; duplicate overgrant terminal safely reasserts hold; blind restoration of the old constraint over accurate overrun data is rejected. Fresh private loopback cluster only, stopped afterward; no downloads, hosted credentials, inference, journal contents or phone access. Evidence: `/private/tmp/voice-hold-local-msknq2zz`; operator-only before-state/proposal in `/private/tmp/voice-hold-review/`.

Independent read-only review identified and resolved transaction-lock placement and schema-drift test gaps. It confirmed the final candidate and13 passing cases have no remaining confirmed blocker for presenting this approval. Explicit owner approval was obtained before application.

## Reviewed execution procedure and rollback

After explicit approval, refresh the exact held snapshot, usage totals, other holds, service health and absence of unsettled calls. Apply only the constraint migration, record its canonical hosted/repository identity, then execute the exact one-record transaction. Verify634 used/600 reserved, limits unchanged, unrelated data unchanged, zero holds only if this was the sole hold and no new anomaly appeared. Inspect existing policy/ledger in read-only mode; do not create a synthetic reservation or provider call merely to test readiness. If anything differs, stop before inference.

Schema rollback is conditional: the old constraint cannot be validated while any accurate used value exceeds its reservation. Never inflate a reservation or truncate usage to make rollback pass. To undo this one resolution, first restore that exact record's held state with `used_seconds=NULL` while preserving634 in the call record, under the same locks and snapshot checks; this restores the original blocked/uncertain accounting state. Reapply the old CHECK only if all rows satisfy it. If another reviewed overrun exists, retain the new valid constraint and investigate instead. No deletion or journal/phone rollback is needed.

The approved execution plan was then to continue the [focused retest](RESPONSES_VOICE_RETEST.md): one paid Simulator call within the remaining$3 total budget/180-second normal bound, same synthetic records and tested acoustic route, new unused fixed Talk ID because the earlier failed capture must be retained. No new phone installation or watchdog change. Verify complete February29 exact reading and correction to February28, then normal End/closure/save, revoke temporary consent/login, empty/expire pilot selection and retain private audio. Do not use a customer conversation for the test. Stage five remains separate.


## Applied result

Hosted migration history records20261204155529/voice_usage_overrun_accounting. The exact guarded operator transaction changed only the approved hold/counter. Hosted readback confirms the original call still closed/final634, original600 reserved,634 used, holdfalse; globalholds0, limits unchanged. The original account's excess remains counted, rather than reset or assigned to the synthetic test. The operator before-image and exact private parameter transaction remain outsideGit. No journal content, consent or other users' usage was changed by reconciliation.

The single following Simulator call closed at63 provider seconds and settled63 against its own600 reservation. Capture/checkpoint/organization/contribution saving passed, but the owner did not have clear spoken test instructions; exact reading/correction were not exercised. Test consent/login were removed and selection emptied/expired. No second paid call or stage-five rollout occurred. [Current result](STATUS.md#responses-voice-pilot-preparation).

## Follow-up timing and supervision review

The owner paused further paid testing. [Investigation and free fault/SQL proof](VOICE_LIMIT_INVESTIGATION.md) distinguish the near-deadline terminal commit from provider634-second measurement and record recommended recovery fixes, not implemented changes. The accounting resolution above remains intact.
