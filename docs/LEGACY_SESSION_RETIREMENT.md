# Compact sessions and reversible legacy retirement

**Document purpose:** Records the approved legacy cloud-session retirement, retained relationships, and exact rollout evidence. Superseded preservation proposals remain historical; they must not be replayed as current migration instructions.

Current development-install rules are in [Device-update policy](DEVICE_UPDATE_POLICY.md): no new phone-to-Mac snapshots; preserve existing backups and explicitly flag gaps in Supabase coverage. Historical backup/retirement evidence below is retained, not a recurring install requirement.

## Approved scope; production retirement completed

The owner chose **remove old raw test conversations, keep every organized journal entry and HWMT finding**. This supersedes the earlier plan to convert all historical raw words. Build 15 is installed from application source `882af8c`; the owner approved the exact deletion scope after verification.

The November 9 pre-retirement census was: 4,722 fragments, 21 old conversation parents, seven daily projections, 18 old receipts, four schema-3 sessions and three schema-4 sessions. Four of six current-table receipts belong to schema 3. All 393 journal entries, six findings, one profile decision, three schema-4 sessions and their two receipts are retained. Empty import_batches is also retired. Journals/findings can retain historical JSON source references; after the owner's deliberate source deletion those references cannot open the deleted raw conversation. No new relationship is invented and no journal/finding payload is rewritten.

`20261109022427_retire_legacy_voice_storage.sql` is deployed as production migration **20261109022427_retire_legacy_voice_storage**. It locks the affected tables, records the 24 retired source identities (20 legacy-only and four schema-3) in private `journal_internal.retired_voice_sessions`, removes only the four old compact sources and their four receipts, drops the five obsolete public tables without CASCADE, removes old daily/legacy RPCs and restricts current writes to schema 4. An unexpected dependency, unknown format or nonempty import bookkeeping aborts. These ID-only tombstones prevent offline/older clients from recreating deleted sources; they are not transcript payload or duplicate journal data. Authenticated owners can read only their own IDs through `retired_voice_session_ids()`; clients cannot alter them.

The installed client reads current journal/findings/session/receipt tables only. Backup skips retired source receipts, and the outbox excludes retired IDs from upload/inspection/pending status while retaining phone text. Failure to fetch authenticated retirement status holds uploads visibly rather than guessing. Local SwiftData caption models, historical decoders and full lossless capture remain necessary for existing phone data, recovery and private backup restoration. They are not cloud fragment writers. Session contributions remain the active exact-revision/deduplication link between a session and its organized day.

## Rollout procedure and acceptance

1. Complete offline, isolated SQL and real local Auth/REST/Swift SDK checks against the final schema. Keep the hang-optimized capture path and source/receipt ordering.
2. Keep the exact private export and schema/ACL capture outside Git. Rehearse **committed** retirement followed by restoration, then hash/read back the retained backup. This is separate from an in-transaction ROLLBACK test. A later rollback requires checking for newer writes; do not overwrite them.
3. Prepare the signed replacement, then verify an idle phone and fresh consistent app backup. Build 14 still queries the old tables, so it cannot remain the active client after the drop. Do not install the new binary before its required retirement-status RPC is available either. Perform the migration/install as one coordinated idle rollout with advance notice.
4. Immediately before production deletion, recheck exact inventory/fingerprints and get **exact-scope action-time confirmation**. Execute a single transaction with expected snapshot guards; stop if a writer changed the approved scope. Retain journals/findings/profile/current sessions, readable view, Auth/settings and phone recovery data.
5. Verify production tables, grants, FKs, tombstones, blocked old writes and current rollback-only synthetic writes. Install the exact signed candidate after the existing backup/notice gate. Check its authenticated receipts/retrieval and a separately guided physical Talk; distinguish synthetic proof from phone acceptance.
6. Record each actual gate in Status. A prepared migration or a new binary is not completed retirement.

## Historical inventory

At the earlier November 7 review, installed build 9 (following the initial build-5 cutover) uses one compact `session_conversations` row for each Talk-to-End session, both speakers included. Multiple sessions can share a day; there is no daily session limit. `StoredConversation` omits caption proof arrays. `SupabaseBackup` dispatches the session RPC and its active snapshot selection skips old raw construction, preserving the hang repair. Day memory and missing-only restore prefer compact sessions while still reading compatibility tables. Local restored turns use explicitly derived identities, not original caption IDs. HWMT/source references and final session receipts retain their existing links.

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

## Historical decision boundary (superseded by approved removal above)

The owner's November 7 full brief rejects empty compatibility views that hide retained history. The earlier archive-and-empty-views proposal is superseded and must not be deployed. Its previous synthetic results remain historical evidence only; the obsolete rehearsal is removed from the current test gate.

No history conversion is needed for new sessions. Until the owner identifies disposable records precisely, retain the four historical tables and their current owner-scoped reading/restoration paths. This preserves history without supporting an obsolete binary's future writes. Current readers still query those tables; deleting or moving them before replacing the readers would break restoration or hide history.

The dated side audit supplied with the brief reports **4,768 historical rows**: 4,722 `transcript_fragments`, 21 `conversations`, seven `daily_conversations`, 18 `journal_contributions`. It also reports **392 journal entries**, four findings, one compact session and one session receipt. These are supplied dated counts, not a new live census. Existing import evidence includes 128 dates from 2025 and 247 dates reviewed from the 2026 documents; phone backups also contain recordings. Calling all current data demo data does not establish that this imported history is disposable.

## Historical preservation proposal (superseded)

1. Preserve the current compact session, journal, findings, session receipt, Auth, settings, credentials, audio, outbox and unresolved recovery. Obtain an exact owner-approved set of disposable old sessions; report any imported-history or recording overlap before deletion. An all-history reset is not implied.
2. Separately prepare a write cutoff: revoke authenticated INSERT/UPDATE on the four historical tables and execution of the three old daily checkpoint/refresh/reconcile RPCs, retaining owner-scoped SELECT. Verify the shared current sync function still accepts journal/findings/session receipts and that each old write fails atomically. Inspect grants on PUBLIC and all client roles. No such cutoff has been applied in this task.
3. Before any record retirement, export the exact rows, schema, FKs and permissions to an independently verified private backup. The old fragments and receipts reference old conversation parents; old receipts also reference journal days. Delete no journal/findings/Auth/settings merely to satisfy an old-parent FK. Current session receipts reference `session_conversations` separately and must remain.
4. If history is retained, keep it readable/restorable. A private archive is only acceptable after an authenticated lossless reader/restore path exists and passes SDK tests. Empty views are not an acceptable substitute. If the owner confirms a disposable subset, generate an exact transactional, FK-ordered removal plan and obtain action-time confirmation. Counts and fingerprints must be rechecked at that point.
5. Remove old readers/models only after tracing current local recovery, organization and restore consumers. `VoiceTranscriptFragment` remains the phone's exact caption/recovery evidence; its name does not make it obsolete. The lossless snapshot mode is still used for restore/conflict checks. Neither is a deletion candidate now.

## Earlier rollback proposal

The writer-cutoff rollback is the exact captured grants and function ACLs, restored transactionally after inspecting current outboxes. A data rollback requires the verified export and reconciliation of newer rows; retaining an old app binary is neither necessary nor sufficient. No archival, production write cutoff or row deletion has occurred. Build 9 has since been installed after verified backup/idle checks and advance notice; [actual proof and limits](VERIFICATION.md#shared-reading-and-profile-backup--november-7). No unattended real Talk was run. Any retirement still requires synthetic SDK/SQL proof that retained reads/restore work and that the current session/journal/receipt writes survive the cutoff.


## Completed rollout

Exact guarded production deletion, hosted rollback-only checks, backup/idle revalidation and in-place build-15 installation are complete. Journals/findings/profile were unchanged by the migration; a subsequent ordinary app rating upload is recorded separately in Verification. Current phone authenticated reading succeeds; new physical Talk acceptance remains unrun. The rollback export is retained outside Git. [Actual evidence and limits](VERIFICATION.md#production-retirement-and-build-15-acceptance).
