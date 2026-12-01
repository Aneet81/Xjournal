# Migration history reconciliation

**Document purpose:** Record the verified relationship between repository SQL and the existing hosted migration ledger, including deliberate safe-replay exceptions. This is an audit record, not a database deployment runner.

## Outcome and scope

The December 1 investigation of the post-PR66 Supabase check found 29 local files and 34 hosted records. Eleven filenames used earlier authoring timestamps, seven deployed changes were maintained outside the migration folder, and two local candidates were not independently recorded as applied. Reconciliation uses the actual hosted version identifiers in the repository. The production ledger, schema, grants, journals, consent, jobs and running services are not rewritten or replayed.

Supabase's official read-only `migration list --remote` now pairs all 34 local/remote versions. `db push --remote --dry-run` reports `upToDate: true`, no migrations, seeds or roles. These checks are not an actual deployment or a successful rerun of the old merged-main check. The source change must land on main before that integration sees the repair.

## Verified identities

| Former authoring version | Recorded hosted version, now the filename | Change |
| --- | --- | --- |
| `20261108173839` | `20261108190259` | full_transcript_session_packages |
| `20261109015246` | `20261109022427` | retire_legacy_voice_storage |
| `20261109033155` | `20261109040948` | scheduled_backend_hwmt |
| `20261109044100` | `20261109044251` | hwmt_waiting_clock_deadline |
| `20261111062203` | `20261123002545` | explicit_ai_sharing_consent |
| `20261122120000` | `20261124233416` | talk_beta_admissions |
| `20261127230020` | `20261128000334` | journal_embedding_pipeline |
| `20261128233754` | `20261130015925` | unified_workflow_recovery |
| `20261129002920` | `20261130015934` | shared_text_request_admission |
| `20261129014040` | `20261130015944` | durable_journal_services |
| `20261129173708` | `20261130015955` | shared_voice_allowances |

Seven existing hosted identities are now represented in the canonical folder: `enable_hwmt_cron`, `journal_gateway_session_access`, `journal_talk_test_permit`, `hwmt_privacy_safety`, `text_ai_request_leases`, `hwmt_original_sources`, and `hwmt_fairness_capacity`. Existing operator SQL supplied five source bodies; two generic, secret-free privacy/lease bodies were retrieved from the recorded ledger. The cron exception below retains its source outside automatic execution. Historical permit SQL seeds no permits and creates no new runtime caller; retained permit retirement remains separately gated.

`supabase/migration-history.json` records each version/name, prior source path, local SHA-256 and recorded-SQL SHA-256. Comparison categories are 22 exact bodies, five old statement-separator serializations, three outer-whitespace differences, one deployment-comment difference, one added timeout prefix, one snapshot-assertion variant, and one manual-activation marker. This distinguishes identity/provenance from literal SQL equality.

The five old serialized records exactly equal the repository statements concatenated after removing only their top-level terminators and surrounding statement whitespace. Quoted literals and function bodies are preserved; global whitespace/semicolon stripping is not an equivalence test. The profile record adds only two `SET LOCAL` timeout statements. Scheduled HWMT differs only in its deployment comment. The historical retirement record adds two read/check-only snapshot assertion blocks and a different header comment; all 39 remaining statement chunks match exactly. Private snapshot fingerprints remain in the protected ledger export, outside Git.

## Preserved boundaries

`20261109041142_enable_hwmt_cron.sql` is explicitly a historical no-op marker. The production version already records an operator activation; its exact operation and hash remain at `supabase/operations/enable_hwmt_cron.sql` and in the manifest. Fresh databases/previews must not schedule calls to the production origin or inherit secrets from an automatic migration. Fresh activation requires the existing separate operator deployment. The marker neither changes the ledger nor claims that a fresh scheduler is active. This is an intentional safe replay difference, not byte-equivalent SQL.

Two files are preserved in `supabase/candidates`, outside automatic discovery:

- `personal_layout`: the live `personal_layouts` table is absent. Do not falsely mark it applied. This remains a real feature deployment gap with its existing scope and approval boundaries.
- `hwmt_recovery_readiness`: the older full-function replacements are superseded. Later recorded consent/privacy/source/fairness/recovery definitions retain receipt/readiness safeguards. Replaying the old candidate would replace newer protection. The fresh recovery regressions verify the final chain instead.

The live migration table contains additional audit fields (`created_by`, `idempotency_key`, `rollback`), which remain untouched. No record is deleted, relabelled or manufactured. New database changes were authorized by the owner if necessary; none are needed for this reconciliation. Any future history repair must preserve these facts and cannot treat this manifest as permission to apply or undo SQL.

## Verification and recovery

The full 34-file sequence runs successfully on a new empty loopback-only PostgreSQL 17.11 database with synthetic Auth and the inspected Supabase public-schema default grants. Real pgvector 0.8.2 is used. The cron marker leaves scheduling inactive, and the unapplied layout remains absent. Existing embedding, consent, deletion-boundary, recovery, shared-text and durable-service SQL regressions pass, including competing worker/text claims and the real SQL/Edge/worker/watchdog integration with a synthetic provider. This is native PostgreSQL verification, not a full hosted Supabase stack or a new real-provider/phone test.

The PR67 Codex P2 finding also exposed the same obsolete placeholder creation in `run_voice_allowances.py`. A fresh run reproduced the existing-relation failure before the allowance tests. The fix removes that duplicate setup while retaining the deliberate embedding/vector exclusion. A new fresh run passes durable replay/privacy/watchdog checks, shared voice limits/deadlines/uncertain charges and the real competing-controller settlement/reservation test. Evidence: `/private/tmp/xjournal-embedding-sql-nbtxpkzf`; the owned PostgreSQL process stopped. Independent scoped review found no blocker. No production service, migration, permission or data changed.

The harness no longer installs placeholder privacy tables or overwrites migration-produced functions with a later fixture. Three synthetic account-deletion inserts now include the actual required request UUID. Initial failures exposed missing temporary pgvector metadata, those previously simplified deletion shapes, and missing Supabase default grants in plain PostgreSQL; the temporary package/setup and synthetic fixtures were corrected without changing live permissions or weakening constraints. Evidence: `/private/tmp/xjournal-embedding-sql-e17rcn2z` (owned process stopped).

`python3 scripts/verify_migration_history.py --history-json <private-ledger-export>` checks the reviewed version sets and both source/recorded hashes without printing SQL or writing to a database. Its regression test rejects changed SQL literals, versions and files. A private before/after full ledger export preserves all audit columns; no customer content was exported. Keep these exports and any historical private assertions out of Git.

Rollback of this source-only reconciliation is reverting its task-branch commit; do not run a down-migration or `migration repair`. Already applied production versions remain valid. Preserve the existing operator scripts, candidates and hashes. The prior PR66 four-migration backup decision is historical; no restore, new backup waiver, paid request, app installation or service rollout is introduced here. [Current delivery](STATUS.md#migration-history-reconciliation); [backend relationships](SUPABASE.md#pr66-applied-migration-identity-mapping).
