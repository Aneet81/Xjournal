# Compact sessions and reversible legacy retirement

## Current versus historical

The installed build 5 already uses one compact `session_conversations` row for each Talk-to-End session, both speakers included. Multiple sessions can share a day; there is no daily session limit. `StoredConversation` omits caption proof arrays. `SupabaseBackup` dispatches the session RPC and its active snapshot selection skips old raw construction, preserving the hang repair. Day memory and missing-only restore prefer compact sessions while still reading compatibility tables. Local restored turns use explicitly derived identities, not original caption IDs. HWMT/source references and final session receipts retain their existing links.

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

Newly assembled turn IDs in the candidate build are opaque session/turn UUID identities, not provider caption IDs. Existing turn IDs are deliberately preserved because saved HWMT/profile/recovery evidence can reference them. Turn IDs inside one session are not separate cloud rows. Local exact caption IDs remain recovery evidence on the phone.

## Smallest practical decision

No history conversion or rewriting is required for future sessions. Keeping the legacy tables as clearly marked history is the smallest no-deployment option. To remove their clutter from the normal public cloud surface, prefer moving the four dependent physical tables into a private archive together, with empty read-only compatibility views at their former names. This is a **proposal**, not an applied migration. No rows/schema have been changed by this task.

The candidate archive contains **4,768 rows** at the inspected cutoff: 4,722 + 21 + 7 + 18. Counts must be recaptured at action time. Keep `journal_entries` (391 inspected), `daily_findings` (4), `session_conversations` (1), `session_contributions` (1), `import_batches` (0), all local data/audio/outboxes, Auth and settings intact. Do not drop or purge the archive.

## Proposed ordered rollout

1. Establish a quiet cutoff and independently recoverable, verified cloud export plus fresh complete idle-phone backup. Capture table/column definitions, ACLs, policy/function/trigger definitions, constraints, exact counts and per-row fingerprints. The build-5 backup provenance is recorded separately; it is not a claim of a new action-time export. Preserve phone/cloud differences and local-only recovery/profile/partial-organization state.
2. In one reviewed transaction, revoke client execution of `checkpoint_daily_conversation(jsonb,bigint)`, `refresh_daily_conversation(date)` and `reconcile_daily_conversation_sources(jsonb,bigint,bigint)`. Move `conversations`, `transcript_fragments`, `journal_contributions` and `daily_conversations` to an unexposed archive schema; revoke client schema/table privileges. Moving physical tables preserves relation identities, rows, indexes and FKs. The legacy receipt FK still points to its archived conversation and the original public journal day; the new receipt FK still points to `session_conversations`.
3. Create public empty **typed-column, security-invoker, SELECT-only views** at those four names. They must use typed NULL expressions with `WHERE false` and **no archive dependency**, so clients require no archive access. Current readers SELECT all compatibility tables; removing names outright would produce failures. Old writes through direct REST/shared sync must fail atomically. Keep `sync_journal_records` for journal/findings/new receipts: its legacy refresh branch runs only when old raw tables were touched. An old binary can no longer cloud-save raw speech; it needs an update, not silent fallback.
4. Reload PostgREST schema cache, verify authenticated reads by session/date, missing-only restore into an isolated store, journal/HWMT/receipt backup, owner/nonowner controls, explicit denial of each old route and archive invariants. Check the installed phone's legacy receipt cache/holds: unchanged old acknowledged receipts should not be resent, and no remaining legacy retry may block independent new batches. New compact sources and complete context must round-trip. Monitor for old-writer attempts rather than assuming all clients upgraded.
5. Perform a fresh real phone Talk/End and offline/reconnect test after notice and any needed candidate installation. Confirm one new session row, no fragment/daily growth, user-only organization, durable receipt and exact retrieved text. Never launch paid voice/microphone as part of an unattended synthetic check.

## Rollback and evidence limits

Before committing a rollout, any assertion failure rolls back its whole transaction. After commit, restore the saved definitions/ACLs in a reviewed transaction: drop only the empty compatibility views, move the same physical archived tables back into public, restore exact original privileges and reload the API schema cache. Retain compact tables and all newer rows. Do not downgrade the binary or re-enable old writers blindly; inspect new state and preserve outboxes first. Because archive OIDs/FKs are retained, this does not require copying or reconstituting transcript words.

`supabase/tests/legacy_retirement_rehearsal.sql` rehearses the move/views/revocations in a synthetic transaction and rolls back. It checks fingerprints/OIDs/FKs, empty compatibility reads, private archive denial, rejected old writes, modern session/journal/finding/receipt replay and owner isolation. It passes PGlite and the disposable native PostgreSQL stack. It is deliberately **not** under migrations and must never be run against production as a migration. A generated production migration, exact saved ACL rollback, PostgREST cache behavior and SDK/phone behavior after committed archival remain rollout gates; this test alone does not authorize them.

The current task stops at code/test preparation. Production archival, writer cutoff, phone installation and permanent deletion are not performed. Any permanent deletion would need a separate exact-scope action-time decision; reversible archival is sufficient to hide historical word rows without destroying them.
