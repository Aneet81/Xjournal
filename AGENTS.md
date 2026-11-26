# Journal Voice: start here

**Document purpose:** Defines mandatory repository instructions, privacy constraints, approval gates, and which documents the coding agent must consult. It governs work in this repository; historical instructions are reference only.

At the beginning of each new task, and after context compaction, read ENGINEERING_PRINCIPLES.md and apply its engineering philosophy throughout your work.

## Product direction

SELF TALK is being built for multiple users, each with their own account and private journal. Apply [Accounts and privacy](REQUIREMENTS.md#accounts-and-privacy) to every change. Treat existing personal history, private archives, test-account exceptions and the product owner's phone as migration or verification cases, never defaults for other users. In storage code, “owner” means the record's user, not the product owner. Preserve account isolation, per-user consent and recovery across asynchronous work. Customer membership must not imply operator/admin access. Check the [current gaps](docs/STATUS.md#multi-user-direction-review) before claiming multi-user readiness.

Protection of real user data does not freeze development. Proceed with authorized code changes, removal of obsolete source code, documentation updates and tests using clearly isolated synthetic data. Historical personal-import approvals and no-deletion notes apply to their named data/actions; they do not require repeating old migrations or asking again for routine work. If a real data operation is necessary, identify the exact affected records and finish independent development before requesting its concrete approval. Existing production, merge and real-data deletion gates still apply.

## Repository and privacy rules

- Canonical repository: `git@github.com:Aneet81/Xjournal.git` (private).
- Use only the root `MirrorJournal.xcodeproj` in this workspace. Do not create another project/export copy or similarly named app project unless the owner explicitly requests one. Build products and private data backups are not project copies.
- Reuse the existing Journal Voice app identity (`com.aneet.mirrorjournal`) and update installations in place. Do not create version-named app copies or separate user installations. Use the existing canonical build-output location; Simulator/test products are distinct from installed apps and their data containers must be inspected before cleanup.
- Before treating any Release product as distributable, run `scripts/verify_release_artifact.py` on the completed app/archive (and the final exported app). Keep its resource allowlist reviewed; Git ignore does not exclude build resources. Never distribute the personal Debug seed archive. See docs/RELEASE_RESOURCE_PRIVACY.md.
- Before committing, inspect the staged diff. Never commit credentials, personal journal data, transcripts, recordings, device backups, or build/test artifacts. Keep the existing private-file exclusions in `.gitignore`.

## Git workflow, review and release gates

- Treat `main` as stable. Do not commit or push directly to `main` without explicit owner approval; standing authorization below applies to task branches, not `main`.
- Before editing, inspect the working tree, current branch and relevant diff/history. Preserve unrelated changes; do not reset, overwrite or silently include another task's work.
- Use a dedicated feature/task branch for each logical task, based on the appropriate branch. Use stable `main` for independent work, or the relevant feature branch when the task depends on its unmerged changes; state that dependency and use the appropriate PR base. Reuse the task branch for follow-up fixes rather than creating duplicate projects or unrelated branches.
- Verify locally with relevant tests and checks before committing. Assess effects on existing behavior, stored data, privacy, compatibility and external services. Scale verification to the change; documentation-only work does not require an app rebuild. Disclose failures, skipped checks and unverified behavior.
- The owner authorizes committing and pushing completed, verified task-branch changes and creating or updating their PR. Use focused commits describing the actual change; inspect the staged diff first and obey the privacy exclusions above. Do not force-push, rewrite shared history or overwrite unrelated work. Report any push/PR failure or work left unpublished.
- Obtain independent review for significant changes before declaring them ready to merge or release, especially changes to saving/recovery, account access, data handling, schemas, AI behavior or external services. Report the review findings and their disposition. This review requirement authorizes a narrowly scoped read-only reviewer agent when needed; otherwise retain the one-agent workflow below. If independent review is unavailable, report that gate as pending rather than calling self-review independent.
- Physical-device testing may use a feature-branch build before merge. Preserve the existing app identity/data and follow the [low-friction device handoff](docs/VERIFICATION.md#device-installation-and-test-handoff): verify technical preflight yourself, reuse current owner readiness, and combine necessary physical checks into one task-specific test. Do not repeatedly ask for closure or a separate generic opening/entry confirmation. Verify idle/settled state, follow the [device-update coverage/risk preflight](docs/DEVICE_UPDATE_POLICY.md), and give advance notice before installation. Do not create or require iPhone app-data copies on the Mac; retain existing backups and flag unsynced/local-only data before installs or data-affecting actions. Physical testing does not authorize a merge or backend deployment.
- Never merge a PR without explicit owner approval. Approval to implement, commit, push, create a PR, review or test is not approval to merge.
- Production backend deployments and database migrations each require separate explicit owner approval for their concrete scope. A PR approval/merge or phone installation does not authorize either action. Keep the existing backup, rollback and exact-scope permanent-deletion gates.
- Report the branch, PR, pushed commit, affected functionality, verification/review results, risks and remaining gates. Distinguish local code/tests, hosted verification, deployed backend, installed build and physical-phone acceptance; never imply one proves the others.

## Voice constraint

- Use the existing GPT voice for every spoken response, including exact journal readback. The owner explicitly rejected and reverted the iPhone/system reader. Never add `AVSpeechSynthesizer`, Apple/iPhone speech voices or an automatic system-voice fallback. Only a new explicit owner decision may reverse this constraint. Preserve the current conversational style and selected GPT voice.

## Mandatory: interpreting the owner's messages

For every owner message, read and apply the [User prompt guide](docs/USER_PROMPT_GUIDE.md) before deciding how to respond or act. Give every message a quick interpretation; complete the relevant investigation before any edits. Explain the intended approach in simple, nontechnical English. Reread the guide after context compaction before continuing work.

When replying to the owner, use everyday words and avoid technical terms. Follow the [Codex response guide](docs/CODEX_RESPONSE_GUIDE.md).

## Read only what the task needs

| Document | When to read |
| --- | --- |
| [User prompt guide](docs/USER_PROMPT_GUIDE.md) | Mandatory for every owner message; investigate before edits and reread after context compaction. |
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
