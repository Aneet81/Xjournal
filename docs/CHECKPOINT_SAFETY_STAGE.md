# Daily checkpoint safety stage

Goal: reuse the staged local-first outbox/RPC and make validated daily captions readable/restorable before cutover. Existing immediate SwiftData captions remain active; staged capture stays off by default.

Approach: keep exact immutable in-flight requests, acknowledge only matching revisions, retain newer local speech and isolate failed sessions. Avoid per-audio-buffer archive rewrites. Validate daily source proofs, expand them once per covered session, retain original conversation/receipt metadata and reject differing legacy evidence. Reader tables remain separate from writer tables. Missing metadata is an explicit hold.

Scope: native capture/reader/restore code and tests, existing SQL repair/tests. No new table, provider or dependency. No SwiftData schema change. No live mutation, install, default switch, historical rewrite or source deletion. Preserve recovery commit 01c0c65 and unrelated edits.

Acceptance: durable local captions; 30-second/End best-effort sync; frozen lost-ack replay; independent sessions; exact ordering, speaker and timestamp preservation; no duplicate mixed-source speech; missing/conflicting evidence blocks restore; non-uploadable local records cannot be overwritten; SQL identity locks and replay/rollback hold.

Verification: focused native and isolated SQL tests, migration rerun/rollback. Real hosted Auth/concurrent connections, reader/device acceptance and legacy-only catch-up remain deployment gates. Old fragments and conversation metadata remain intact.

## Seven-improvement checkpoint

| Area | Existing/result of this stage | Remaining |
| --- | --- | --- |
| Grounded recall | Existing single-day lookup/cache/readback now accepts validated daily caption evidence | Selective recent/multi-day recall, optional hybrid search |
| Daily saving | Local outbox, exact proofs, retry/receipt isolation, 30-second/End cadence and reader/restore bridge tested | Hosted repair/Auth/concurrent clients, old-writer catch-up, historical conversion/default activation |
| Local recovery | Commit 01c0c65 retained; restored-no-audio fallback is explicit and nonempty | Phone interruption/background/acoustic acceptance |
| Live delegation | Existing GPT-Live client delegation retained | Only verified further gaps; no rebuild in this stage |
| Correctable profile | Existing source-linked journal/receipt evidence retained | Editable evidence-linked profile and incremental updates |
| Cost controls | Existing duration, bounded extraction and reflection policy retained | Durable usage/cost measurement, budgets and measured text-model evaluation |
| Security/privacy | Owner RLS/Auth, Keychain and exact source guards retained; no credential changes | Hosted acceptance/security review and production credential strategy |

No seven-area completion claim, model switch, paid upgrade or recurring service was introduced. Next implementation stage requires coordinated review.
