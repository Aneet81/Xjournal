# Latest-build review and remaining goal

This is an incremental implementation of the owner's November 7 full brief, not a claim that all priorities A–E are complete. The local Swift project remains canonical. Build 5 is the last verified installed version. No production mutation, phone operation, paid model call or private-content benchmark is part of this review.

## Findings by perspective

| Perspective | Evidence and conclusion |
| --- | --- |
| Security | `session_contributions` RLS and FK checks scope receipts to the authorized owner and closed source. The primary key is case-sensitive while the source FK is lowercase. A synthetic authenticated RPC reproduced two receipts for the same logical UUID. This is a same-owner integrity defect, not demonstrated cross-account access. The prepared unique constraint applies to direct inserts as well as RPCs. Existing owner-generation, post-auth dispatch and restoration checks remain. |
| Correctness | `DailyConversationBridge.normalize` now refuses differently spelled/conflicting receipts before choosing evidence. Exact same legacy/current copies may still coalesce. `SupabaseSnapshots.restore` preserves original local pieces and performs conflict validation before writes. A synthetic blank compact restore without a final receipt reproduced an organization request and new processing checkpoint despite unknown prior partial application. Such restores now retain `restoredNeedsReview`; coordinator recovery, explicit retry, direct application and organization cannot clear it. Existing journal text and both-speaker source remain. Day-memory results expose the uncertainty and withhold conflicting receipt evidence. |
| Architecture | Active schema-3 session writes and separate journal/HWMT/receipts are retained. Local caption models, outbox proofs and full snapshots have current recovery/restore consumers; removing them would be unsafe. The old archive/empty-view proposal contradicts the brief and is withdrawn. |
| Performance | Active/receipt-only snapshot selections retain the hang fix; full capture remains lossless. Restore now decodes compact documents once rather than twice. Existing synthetic archive and actual mocked-sync benchmarks run in regression; their timings are Simulator observations, not new physical measurements. |
| Maintainability | The fix uses the existing normalized `session_key` and receipt bridge, with no extra dependency or storage framework. Architecture/retirement documentation is corrected. The obsolete empty-view rehearsal is removed, without changing the historical test record. |
| Rollout | Production inspection confirms the new unique constraint is absent and one receipt represents one logical session; no existing alias was observed. Security advisor still reports disabled leaked-password protection. The app uses email codes/links; no Auth setting or paid tier was changed. Production deployment and phone installation remain separate gates. |

The database choice follows [PostgreSQL's unique-constraint contract](https://www.postgresql.org/docs/current/ddl-constraints.html#DDL-CONSTRAINTS-UNIQUE-CONSTRAINTS): a composite constraint covers every insertion path and competing transactions. [Supabase RLS and grants](https://supabase.com/docs/guides/database/postgres/row-level-security) remain separate protections. The existing [password-protection advisory](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection) is not silently dismissed or changed.

## Priority status and next dependencies

| Brief priority | Actual status |
| --- | --- |
| A — reliable restoration | Receipt integrity and explicit unknown-organization holds implemented. A blank restored compact session without a completion receipt stays held even if it was actually never organized: absence is not proof. Same-phone restore preserves known local metadata/processing evidence. No automatic merge/release UI is added; later receipt disagreements use the existing conflict review. User profile acceptance/corrections/dismissals remain in `PersonalProfileStore.Archive`, phone-local. Partial organization proposals and audio-recovery decisions are not fully backed up. A durable decision backup with revision/owner checks and cross-store acceptance remains unfinished. |
| B — one reading interface | `DayMemoryReader`/`DailyConversationBridge` already combine day-scoped sources with validation. Session-ID retrieval and a single documented response covering all pending/recovery states for authorized agents are not yet a complete public contract. No unrestricted access or new agent platform is added. |
| C — retire obsolete storage | Empty-view archival rejected; retained history stays retrievable. Writer cutoff and exact demo-only data scope remain proposals in [the retirement plan](LEGACY_SESSION_RETIREMENT.md). Imported history and recordings prevent assuming a blanket disposable scope. No rows/tables are deleted. |
| D — simpler metadata | One redundant compact decode removed. Current IDs/revisions/timing/uncertainty and evidence links remain because active recovery, HWMT and receipt readers consume them. No unsupported claim that the raw session can be reduced to an all-or-nothing processing boolean. |
| E — temporary diagnostics | Existing bounded local-only diagnostics preserved. No remote upload added. Recovery sources remain durable private content, not disposable logs. |

## Exact production gate

Prepared migration: `supabase/migrations/20261107155118_unique_session_receipt_identity.sql`.

It adds **only** `UNIQUE(user_id, session_key)` named `session_contributions_owner_session_unique` on `public.session_contributions`, creating its supporting unique index. It does not rewrite/delete rows, change RLS/grants/RPCs, retire legacy tables or change Auth. The table DDL needs a short exclusive lock; a bounded lock timeout and transaction are required during rollout. Recheck normalized duplicate counts immediately before deployment. Existing aliases make the migration fail; do not auto-merge or delete them.

Before committing a deployment, verify the exact schema definition and run rollback-only synthetic direct/RPC alias, replay and owner-isolation checks. Compare pre/post existing-row fingerprints. A failure rolls back the transaction. After a committed deployment, rollback removes only this named constraint/index with `ALTER TABLE public.session_contributions DROP CONSTRAINT session_contributions_owner_session_unique`; retain every row and all other constraints. Removing it reopens the defect and requires a deliberate rollback decision.

Production execution needs the owner's approval under the full brief's mutation gate. The latest candidate should be signed and source-hash verified; installation separately requires a fresh consistent backup, idle/settled phone and advance notice. Synthetic proof does not establish physical Talk, lock/offline or device-loss acceptance. No old build must be installed for rollback.
