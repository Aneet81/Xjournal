# Compact sessions and reversible legacy retirement

## Renewed retirement scope — not executed

The owner now requests removal of obsolete cloud fragment storage and unnecessary historical formats, keeping the database required by the latest build. Repository installation evidence identifies build 14, not build 12. Preserve organized journal/history and useful raw words while eliminating obsolete representation; no broad journal reset is authorized. The prior inventory below is historical.

The November 8 live review found 4,722 fragments, 21 old conversation parents, seven daily projections and 18 old receipts; seven compact sessions comprise four schema-3 and three schema-4 records. Six session receipts, 393 journal entries, six findings and one profile decision remain active; import_batches is empty. Recheck counts at execution.

Session contributions are not redundant: current client backup/restore, the session source guard and receipt trigger require them. They link the journal day and exact session revision and prevent repeat application. Retain this active relationship unless a tested replacement is delivered. No artificial child table is required for an independent entity.

Execution brief: first reconcile retained legacy words and receipt/source references into the supported session contract, then test actual SDK reads/restoration and current writes without legacy table dependencies. Block obsolete authenticated table/RPC writes, test direct and RPC bypasses, and prepare dependency-ordered removal with a verified private export and rollback. Preserve local pending caption evidence until its distinct durability consumers are replaced. Convert existing schema-3 rows only after source/receipt/HWMT/profile references have been reconciled. Do not deploy a cutoff that breaks current acknowledged legacy receipt uploads or the compatibility promotion bridge. No deletion, migration, cutoff or installation has occurred in this step.

Acceptance requires exact text preservation, no duplicate organization after retry/relaunch, owner isolation, current session/journal/receipt saving, historical read/restore, old-writer rejection and matching hosted inventory. A new binary alone is not completion.

## Historical inventory

The current installed build 9 (following the initial build-5 cutover) uses one compact `session_conversations` row for each Talk-to-End session, both speakers included. Multiple sessions can share a day; there is no daily session limit. `StoredConversation` omits caption proof arrays. `SupabaseBackup` dispatches the session RPC and its active snapshot selection skips old raw construction, preserving the hang repair. Day memory and missing-only restore prefer compact sessions while still reading compatibility tables. Local restored turns use explicitly derived identities, not original caption IDs. HWMT/source references and final session receipts retain their existing links.

A read-only production metadata snapshot inspected during this review found:

| Object | Rows | Latest raw update (UTC, November 6) | Treatment |
| --- | ---: | --- | --- |
| `session_conversations` | 1 (22 turns) | 18:15:11 | Current canonical raw source; keep |
| `session_contributions` | 1 | 18:15:14 | Current journal/session receipt; keep |
| `transcript_fragments` | 4,722 | 13:29:34 | Historical caption rows |
| `conversations` | 21 | 13:55:46 | Historical metadata parents |
| `daily_conversations` | 7 | 13:55:46 | Historical daily raw projections/proofs |
| `journal_contributions` | 18 | 13:55:46 | Historical receipts |

The compact row contains none of `fragmentIDs`, `sourceEventIDs`, `sourcePieces` or `sourceHashes` recursively. The screenshot's extracted `sessions[].turns[].fragmentIDs` matches the historical daily format. Library resolved the original only to a pointer/extracted text; image pixels were not inspected. These counts are a dated snapshot, not a guarantee that another client cannot write later.

Newly assembled turn IDs in the current build are opaque session/turn UUID identities, not provider caption IDs. Existing turn IDs are deliberately preserved because saved HWMT/profile/recovery evidence can reference them. Turn IDs inside one session are not separate cloud rows. Local exact caption IDs remain recovery evidence on the phone.

## Current decision boundary

The owner's November 7 full brief rejects empty compatibility views that hide retained history. The earlier archive-and-empty-views proposal is superseded and must not be deployed. Its previous synthetic results remain historical evidence only; the obsolete rehearsal is removed from the current test gate.

No history conversion is needed for new sessions. Until the owner identifies disposable records precisely, retain the four historical tables and their current owner-scoped reading/restoration paths. This preserves history without supporting an obsolete binary's future writes. Current readers still query those tables; deleting or moving them before replacing the readers would break restoration or hide history.

The dated side audit supplied with the brief reports **4,768 historical rows**: 4,722 `transcript_fragments`, 21 `conversations`, seven `daily_conversations`, 18 `journal_contributions`. It also reports **392 journal entries**, four findings, one compact session and one session receipt. These are supplied dated counts, not a new live census. Existing import evidence includes 128 dates from 2025 and 247 dates reviewed from the 2026 documents; phone backups also contain recordings. Calling all current data demo data does not establish that this imported history is disposable.

## Smallest safe retirement sequence — not deployed

1. Preserve the current compact session, journal, findings, session receipt, Auth, settings, credentials, audio, outbox and unresolved recovery. Obtain an exact owner-approved set of disposable old sessions; report any imported-history or recording overlap before deletion. An all-history reset is not implied.
2. Separately prepare a write cutoff: revoke authenticated INSERT/UPDATE on the four historical tables and execution of the three old daily checkpoint/refresh/reconcile RPCs, retaining owner-scoped SELECT. Verify the shared current sync function still accepts journal/findings/session receipts and that each old write fails atomically. Inspect grants on PUBLIC and all client roles. No such cutoff has been applied in this task.
3. Before any record retirement, export the exact rows, schema, FKs and permissions to an independently verified private backup. The old fragments and receipts reference old conversation parents; old receipts also reference journal days. Delete no journal/findings/Auth/settings merely to satisfy an old-parent FK. Current session receipts reference `session_conversations` separately and must remain.
4. If history is retained, keep it readable/restorable. A private archive is only acceptable after an authenticated lossless reader/restore path exists and passes SDK tests. Empty views are not an acceptable substitute. If the owner confirms a disposable subset, generate an exact transactional, FK-ordered removal plan and obtain action-time confirmation. Counts and fingerprints must be rechecked at that point.
5. Remove old readers/models only after tracing current local recovery, organization and restore consumers. `VoiceTranscriptFragment` remains the phone's exact caption/recovery evidence; its name does not make it obsolete. The lossless snapshot mode is still used for restore/conflict checks. Neither is a deletion candidate now.

## Rollback and gates

The writer-cutoff rollback is the exact captured grants and function ACLs, restored transactionally after inspecting current outboxes. A data rollback requires the verified export and reconciliation of newer rows; retaining an old app binary is neither necessary nor sufficient. No archival, production write cutoff or row deletion has occurred. Build 9 has since been installed after verified backup/idle checks and advance notice; [actual proof and limits](VERIFICATION.md#shared-reading-and-profile-backup--november-7). No unattended real Talk was run. Any retirement still requires synthetic SDK/SQL proof that retained reads/restore work and that the current session/journal/receipt writes survive the cutoff.
