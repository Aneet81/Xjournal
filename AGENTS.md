# Journal Voice: start here

## Repository and privacy rules

- Canonical repository: `git@github.com:Aneet81/Xjournal.git` (private).
- Use only the root `MirrorJournal.xcodeproj` in this workspace. Do not create another project/export copy or similarly named app project unless the owner explicitly requests one. Build products and private data backups are not project copies.
- Reuse the existing Journal Voice app identity (`com.aneet.mirrorjournal`) and update installations in place. Do not create version-named app copies or separate user installations. Use the existing canonical build-output location; Simulator/test products are distinct from installed apps and their data containers must be inspected before cleanup.
- The owner requests that each completed change be committed and pushed to this repository after relevant verification. This is standing authorization to push completed work; report any push failure or work left unpushed.
- Use focused commits with descriptions of the actual change. Do not force-push or overwrite unrelated work.
- Before committing, inspect the staged diff. Never commit credentials, personal journal data, transcripts, recordings, device backups, or build/test artifacts. Keep the existing private-file exclusions in `.gitignore`.
- Report the pushed commit and distinguish code verification from installation and physical-phone verification.

## Voice constraint

- Use the existing GPT voice for every spoken response, including exact journal readback. The owner explicitly rejected and reverted the iPhone/system reader. Never add `AVSpeechSynthesizer`, Apple/iPhone speech voices or an automatic system-voice fallback. Only a new explicit owner decision may reverse this constraint. Preserve the current conversational style and selected GPT voice.

## Read only what the task needs

| Document | When to read |
| --- | --- |
| [README.md](README.md) | Opening/building the project or orienting a new session. |
| [REQUIREMENTS.md](REQUIREMENTS.md) | Before changing user-visible behavior, data handling or constraints. |
| [Architecture and file map](docs/ARCHITECTURE.md) | Before choosing which source files to inspect or change. |
| [Status and open items](docs/STATUS.md) | Before continuing work, claiming something works, or asking for a blocker to be resolved. |
| [Decisions](docs/DECISIONS.md) | Before changing a previous owner choice; distinguishes active, superseded and proposed decisions. |
| [Verification](docs/VERIFICATION.md) | Before tests, installation, migrations or live service checks. |
| [Private diagnostics](docs/DIAGNOSTICS.md) | When asked to check app logs, trace failures or inspect technical activity; never treat content-bearing recovery files as this log. |
| [Turn capture staging](docs/TURN_CAPTURE_STAGE.md) | Before dialogue grouping, checkpoint saving, or any cutover/migration approval. |
| [Single-day voice memory](docs/DAY_MEMORY.md) | Before date resolution, historical retrieval, delegation, source attribution or follow-up caching. |
| [Organization recovery](docs/ORGANIZATION_RECOVERY.md) | Before extraction validation, partial application, retry or diagnostic changes. |
| [Supabase backend](docs/SUPABASE.md) | Before auth, cloud snapshots, RLS, migrations, first upload or restoration. |
| [Google sync](GoogleAppsScript/README.md) | Before changing or deploying the Sheets contract/server. |
| [Resolved doc conflicts](docs/CONFLICTS.md) | For the November 1 consolidation rationale and identified code gaps. |
| [History](docs/history/README.md) | Only for provenance or a legacy feature; never use archived overrides as current instructions. |

## Light upkeep

- Update the relevant living document when behavior, a decision, proof or a blocker meaningfully changes. Do not prepend dated overrides or duplicate the same rule in multiple files.
- Requirements own intended behavior; architecture owns implementation; status owns evidence/gaps; decisions own rationale. Keep links between them.
- Code establishes implemented behavior, not automatic completion of every requirement. Record a mismatch in Status rather than silently changing an owner constraint.
- Use the latest explicit owner decision for intent. Keep superseded decisions in History; mark unverified claims and proposals clearly. Never turn a proposed integration into an implemented feature in prose.
- After compaction, read this file and Status first, then the relevant document/file-map row. Work with one agent unless the owner authorizes delegation.

## Database relationships and retirement

- Before adding or changing a table, document its purpose, owner, stable key, real parent/child relationships, readers/writers, retry semantics and deletion behavior in docs/SUPABASE.md. Use owner-scoped foreign keys where the relationship is real; document JSON/application-only references explicitly. Independent entities do not require artificial children.
- A replacement is not complete merely because its new writer works. Track old-writer cutoff, retained-data conversion/removal, reader/restore cutover, obsolete code removal and production verification separately in docs/STATUS.md.
- Keep cloud session transcripts plain and speaker-labelled; session metadata belongs outside the text. Do not reintroduce per-caption cloud rows or turn metadata into the schema-4 transcript.
- Do not remove receipt/relationship records because they look like IDs: verify their duplicate-prevention, source-revision and restoration roles first. Preserve those guarantees if their representation changes.
- Prepare and verify exact backup, dependency-ordered migration and rollback before production retirement. Permanent deletion requires the existing exact-scope action-time approval; do not treat a paused retirement as completed or silently carry it into unrelated feature work.

## Storage upkeep

- Keep Xjournal as the active build focus. Avoid retaining obsolete generated exports, duplicate build products, temporary dependency installs and disposable caches after their task is complete.
- During active work, review storage on the first work session when five days have elapsed since the last review (last reviewed November 5, 2026; next due November 10); record each completed review date here. This is an agent-work instruction, not a background scheduler.
- Before cleanup, verify exact paths are rebuildable artifacts and have no active build or open files. Move eligible inactive artifacts to macOS Trash; do not empty Trash automatically. Preserve the current Xjournal build and required dependencies.
- Never treat source projects, documents, journal data, recordings, databases, backups, simulator data or ambiguous files as disposable caches. Leave them intact and report uncertainty. Keep scans targeted and lightweight; avoid builds or large copies for storage review.
