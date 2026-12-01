# Journal Voice: start here

**Document purpose:** Defines mandatory repository instructions, privacy constraints, approval gates, and which documents the coding agent must consult. It governs work in this repository; historical instructions are reference only.

At the beginning of each new task, and after context compaction, read ENGINEERING_PRINCIPLES.md and apply its engineering philosophy throughout your work. Before planning, researching, implementing or handing off a new task or next step, apply [Prerequisites](PREREQUISITE.md).

## Product direction

SELF TALK is being built for multiple users, each with their own account and private journal. Apply [Accounts and privacy](REQUIREMENTS.md#accounts-and-privacy) to every change. Treat existing personal history, private archives, test-account exceptions and the product owner's phone as migration or verification cases, never defaults for other users. In storage code, “owner” means the record's user, not the product owner. Preserve account isolation, per-user consent and recovery across asynchronous work. Customer membership must not imply operator/admin access. Check the [current gaps](docs/STATUS.md#multi-user-direction-review) before claiming multi-user readiness.

## Repository and privacy rules

- Canonical repository: `git@github.com:Aneet81/Xjournal.git` (private).
- Use only the root `MirrorJournal.xcodeproj` in this workspace. Do not create another project/export copy or similarly named app project unless the owner explicitly requests one. Build products and private data backups are not project copies.
- Reuse the existing Journal Voice app identity (`com.aneet.mirrorjournal`) and update installations in place. Do not create version-named app copies or separate user installations. Use the existing canonical build-output location; Simulator/test products are distinct from installed apps and their data containers must be inspected before cleanup.
- Before treating any Release product as distributable, run `scripts/verify_release_artifact.py` on the completed app/archive (and the final exported app). Keep its resource allowlist reviewed; Git ignore does not exclude build resources. Never distribute the personal Debug seed archive. See docs/RELEASE_RESOURCE_PRIVACY.md.
- Before committing, inspect the staged diff. Never commit credentials, personal journal data, transcripts, recordings, device backups, or build/test artifacts. Keep the existing private-file exclusions in `.gitignore`.

## Safety, review and approval boundaries

- Preserve unrelated work and private files. Reuse the same task branch/worktree for related follow-ups. The owner authorizes committing and pushing verified task-branch changes and updating their PR; direct pushes to `main`, force-pushes and shared-history rewrites are not covered.
- Carry explicit approvals forward through the stated steps, scope, budget and conditions without asking again. Implementation-only approval does not authorize a merge, production deployment, database migration or phone installation. Ask only for missing approval or a material change in scope, cost, data risk or destructive impact.
- Significant changes require independent review before merge or release, especially saving/recovery, account access, data handling, schemas, AI behavior and external services. A narrowly scoped read-only reviewer agent is authorized for this purpose; otherwise use one agent. Report any unresolved finding or unavailable review.
- Preserve existing backup, rollback and exact-scope, action-time permanent-deletion safeguards. Never erase or relabel saved work to simplify delivery. Before removing a finished branch/worktree, check unique work, private files and active chats; retain anything uncertain.
- Phone updates must preserve the existing app identity/data and follow the [device-update policy](docs/DEVICE_UPDATE_POLICY.md) and [low-friction handoff](docs/VERIFICATION.md#device-installation-and-test-handoff). Give advance notice, verify idle state and data-coverage risks, reuse current readiness/approval, and do not create phone-to-Mac app-data copies.

## Replies to the owner

Use the single [plain-English response guide](docs/USER_PROMPT_GUIDE.md) for this project's chats. Product behavior, including the voice requirement, belongs in [Requirements](REQUIREMENTS.md).

## Read only what the task needs

| Document | When to read |
| --- | --- |
| [Plain-English response guide](docs/USER_PROMPT_GUIDE.md) | Communication guidance for this project’s chats. |
| [Engineering principles](ENGINEERING_PRINCIPLES.md) | Engineering philosophy for every task and after context compaction. |
| [README.md](README.md) | Opening/building the project or orienting a new session. |
| [REQUIREMENTS.md](REQUIREMENTS.md) | Before changing user-visible behavior, data handling or constraints. |
| [Architecture and file map](docs/ARCHITECTURE.md) | Before choosing which source files to inspect or change. |
| [Documentation review guide](docs/DOCUMENTATION_AUDIT.md) | Before opening or updating a PR, trace the change and review connected documentation. |
| [Architecture follow-up](docs/ARCHITECTURE_FOLLOW_UP.md) | Ordered test-gap, release-dependency and architecture proposals; approval boundaries. |
| [Status and open items](docs/STATUS.md) | Before continuing work, claiming something works, or asking for a blocker to be resolved. |
| [Decisions](docs/DECISIONS.md) | Before changing a previous owner choice; distinguishes active, superseded and proposed decisions. |
| [Verification](docs/VERIFICATION.md) | Before tests, installation, migrations or live service checks. |
| [Device-update policy](docs/DEVICE_UPDATE_POLICY.md) | Before installs, updates, rollback or data-affecting actions; no new phone-to-Mac snapshots. |
| [Private diagnostics](docs/DIAGNOSTICS.md) | When asked to check app logs, trace failures or inspect technical activity; never treat content-bearing recovery files as this log. |
| [Turn capture staging](docs/TURN_CAPTURE_STAGE.md) | Before dialogue grouping, checkpoint saving, or any cutover/migration approval. |
| [Single-day voice memory](docs/DAY_MEMORY.md) | Before date resolution, historical retrieval, delegation, source attribution or follow-up caching. |
| [Organization recovery](docs/ORGANIZATION_RECOVERY.md) | Before extraction validation, partial application, retry or diagnostic changes. |
| [Supabase backend](docs/SUPABASE.md) | Before auth, cloud snapshots, RLS, migrations, first upload or restoration. |
| [Sheets retirement](docs/SHEETS_RETIREMENT.md) | Legacy storage compatibility and external deployment boundaries. |
| [Resolved doc conflicts](docs/CONFLICTS.md) | For the November 1 consolidation rationale and identified code gaps. |
| [History](docs/history/README.md) | Only for provenance or a legacy feature; never use archived overrides as current instructions. |

## Light upkeep

- Before opening or updating a PR, use the [documentation review guide](docs/DOCUMENTATION_AUDIT.md) to trace the change and check related docs beyond the PR diff. Record what you reviewed, update affected docs in the same PR, and recheck affected claims after refreshing the base. Before a merge, follow the mandatory [branch and documentation gate](docs/DEVELOPMENT_RELEASE_WORKFLOW.md#branch-and-documentation-gate); after an authorized merge, verify the merge result and record delivery status separately from deployment/installation. Automated document checks do not establish semantic accuracy.
- Update the relevant living document when behavior, a decision, proof or a blocker meaningfully changes. Do not prepend dated overrides or duplicate the same rule in multiple files.
- Requirements own intended behavior; architecture owns implementation; [Status](docs/STATUS.md#current-delivery-baseline) owns current PR, deployment, installation and acceptance status; decisions own rationale. Link to Status from other documents and label dated evidence as historical.
- Code establishes implemented behavior, not automatic completion of every requirement. Record a mismatch in Status rather than silently changing an owner constraint.
- Use the latest explicit owner decision for intent. Keep superseded decisions in History; mark unverified claims and proposals clearly. Never turn a proposed integration into an implemented feature in prose.
- After compaction, read this file and Status first, then the relevant document/file-map row. Work with one agent unless the owner authorizes delegation or the scoped independent-review rule above applies.

## Database relationships and retirement

- Before adding or changing a table, document its purpose, owner, stable key, real parent/child relationships, readers/writers, retry semantics and deletion behavior in docs/SUPABASE.md. Use owner-scoped foreign keys where the relationship is real; document JSON/application-only references explicitly. Independent entities do not require artificial children.
- A replacement is not complete merely because its new writer works. Track old-writer cutoff, retained-data conversion/removal, reader/restore cutover, obsolete code removal and production verification separately in docs/STATUS.md.
- Keep cloud session transcripts plain and speaker-labelled; session metadata belongs outside the text. Do not reintroduce per-caption cloud rows or turn metadata into the schema-4 transcript.
- Do not remove receipt/relationship records because they look like IDs: verify their duplicate-prevention, source-revision and restoration roles first. Preserve those guarantees if their representation changes.
- Prepare and verify exact backup, dependency-ordered migration and rollback before production retirement. Permanent deletion requires the existing exact-scope action-time approval; do not treat a paused retirement as completed or silently carry it into unrelated feature work.
