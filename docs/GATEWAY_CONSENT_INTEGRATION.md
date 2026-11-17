# Gateway and consent integration — review candidate

**Document purpose:** Records how gateway and AI-consent changes were combined and tested, including resolved races and integration provenance. That source integration is complete; hosted gateway and scheduled-consent activation remain separate gates.

Source integration is complete in main through PR #11/#28; original PR #4/#5 are closed/superseded. The branch topology, dependency steps, and no-merge statements below are historical records. Remaining work is hosted authorization/configuration and acceptance, not repeating those merges.

## Scope and branch structure

`integration/gateway-consent` now targets `main` for combined delivery of PRs #4 and #5. It contains exact PR #5 consent source plus reviewed conflict resolutions and two consent-withdrawal race fixes. It does not change, merge, close or rewrite either existing PR on GitHub; only this new branch combines their code locally. The November 15 integration includes current main through PR #9, including release resource/privacy gates and SELF TALK naming. It is not a public-release or deployed candidate.

Inputs verified November 11, 2026:

| Dependency | Exact remote head |
| --- | --- |
| PR #1 foundation | `2dd418fd3e6e460cc3b2d9ab3cbc5f027b71c84a` |
| PR #4 gateway, PR base | `22474b4f148d6d1483f27585d8353e61a800b8fd` |
| PR #5 consent, included ancestor | `616ff7b6d2334901636f677b3ffeaa25bcf50c96` |

The local integration history reuses the two rehearsal merge commits `1eff2c6`/`22547ed` only (gateway and consent); later rehearsal packaging, privacy, deletion and listing branches are not included. The six-file fix/test delta originates from `c965024`, without copying its broad rehearsal report. Original PR heads remain unchanged. Base/ancestor checks must be repeated if dependencies advance.

## Actual change and conflict resolution

- Shared Responses HTTP dispatch now checks both the account lease and originating consent lease in the same MainActor entry immediately before URLSession dispatch. Separate actor awaits left room for withdrawal between consent validation and gateway dispatch. Already-dispatched provider use remains in the usage ledger; stale results are withheld.
- Live renewal validates the same originating consent before/after refreshed authorization and immediately before raw control-frame transmission. A permission callback in renewal scope checks prevents headless/closing-drain renewal after withdrawal without relying on SwiftUI observation. This preserves GPT Live, microphone capture, journal/recovery and ordinary owner-generation fences.
- Regression tests: withdrawal during suspended gateway authorization sends zero requests; revoke/reallow rejects the original lease at final dispatch; renewal withdrawal without UI observation sends zero control frames. Existing stale-result test now explicitly supplies synthetic consent instead of accidentally failing before testing account revocation.
- Manual conflicts retained both behaviors in ConnectionSettingsView (Debug-only key controls plus sharing Settings), AIUsageLedger (gateway plus consent), LiveVoiceSession, OpenAIVoiceInput (gateway/Release cutoff plus consent), SupabaseBackup (immediate local authority revocation plus consent suspension), and BackupOwnerPrivacyTests (richer logout fixture plus consent tests). Architecture/status/Supabase/verification additive documentation was retained. AppRootView and coordinator auto-merged and were inspected.

## Combined verification at initial integration commit 321592a

- Gateway Node tests: 54 pass (`/tmp/journal-gateway-consent-node.log`). HWMT worker: 12 pass (`/tmp/journal-gateway-consent-worker.log`).
- Consent SQL: all migrations plus explicit consent, HWMT scheduler/readiness/findings checks pass on isolated PostgreSQL 17.11; original marked seed Auth unchanged and owned process stopped. `/tmp/journal-ai-consent-sql-ps_59hwn/report.json`.
- Actual local PostgreSQL/Auth/PostgREST: grants/expiry and 14 lifecycle checks pass, including active-call logout and in-flight ban; seed Auth unchanged and owned services stopped. `/tmp/journal-gateway-auth-sql-gopvvg2y/report.json`.
- Initial broad native run: 576 XCTest executed with one failure in testBundledArchiveHasExpectedDateRangeAndCounts because the clean worktree intentionally lacks the private archive; all three race regressions passed. No personal archive was copied. PR #6 separately changes this test to explicit private-data opt-in; this integration does not import that unrelated packaging work. `/tmp/journal-gateway-consent-final-native.log`.
- Final offline native rerun excludes exactly that private-fixture method in addition to paid Live/native-network suites; 575 XCTest and 11 Swift Testing pass, zero failures (`/tmp/journal-gateway-consent-native-offline-final.log`). All three new race tests pass. No compiler warnings; 17 inherited synthetic SQLite teardown `vnode unlinked while in use` diagnostics remain.
- Independent read-only review of full source diff vs PR #4 found no new confirmed blocker. It required correcting the consent document's original independent-branch wording; that provenance is now explicit here and in the consent contract. Diff/ancestor/remote-head checks pass. No hosted/phone/real-provider or Release artifact acceptance is claimed. No prior isolated PR or broad rehearsal result substitutes for this branch's tests. All fixtures are synthetic. Paid VoiceLiveIntegrationTests and network NativeSupabaseIntegrationTests are excluded from offline native checks.

## Dependency order, limitations and gates

1. Obtain review/approval for the #1/account foundation and #4. This integration PR now targets main and retains both exact parent heads. Review #5's consent design alongside it: those exact changes are already in this branch's ancestry; do not blindly duplicate/squash-pick them. No PR merge or retarget is performed here. If #4/#5 advance or are squashed, reconcile ancestry/diff again before integration.
2. Keep gateway disabled/unconfigured until a concrete production hosting/TLS/secret/cost plan and the session-check functions/grants are separately approved and verified. Consent schedule migration and HWMT worker deployment also require separate approval and old-worker cutoff. Local permission is not a new server-side global AI authorization policy.
3. No production credential/config/model changed. Release remains fail-closed without a valid configured gateway; this work alone does not make Release usable. Current installed personal build is untouched.
4. Preserve pending local journals/recovery on denied/revoked permission, token expiry, logout and account changes. Withdrawal cannot recall already-transmitted data. The unconfigured Debug direct-HTTP route now uses a consent-owned MainActor dispatch helper, validating the original lease and cancellation immediately before URLSession invocation. No direct-key Release fallback is introduced. Withdrawal cannot recall a request already handed to URLSession.
5. PR #6/#7 release-resource/manifest work is now integrated; privacy/provider-retention evidence, SDK manifest concern, public-account decisions and age/content policy remain open. No privacy labels/policies or age rating submitted.
6. Recheck combined behavior after actual dependency integration; hosted synthetic auth/provider tests, real GPT Live long-call/drain/End/reconnect acceptance, the current [device-update coverage/risk preflight](DEVICE_UPDATE_POLICY.md), idle-phone and advance notice before physical install and exact backend deployment approval remain pending. No physical install, deployment, paid call or production mutation is authorized by this PR.

Rollback before activation: leave gateway/production flags off and retain existing data. Do not restore a direct-key Release fallback or weaken permission checks. Any future production rollback requires reviewed scope and preserves quota/revocation/outbox state.

## Debug dispatch and synthetic archive follow-up

Review confirmed the inherited Debug direct-HTTP actor-hop gap. `AISharingConsent.data` validates permission and cancellation in the same MainActor entry that invokes URLSession; `AIUsageTransport` uses it for direct requests. Synthetic tests simulate an earlier successful check followed by withdrawal, revoke/reallow or owner change, and require zero dispatch. Existing in-flight withdrawal/usage accounting tests cover a request already dispatched. Gateway checks and Live renewal are unchanged.

The excluded `testBundledArchiveHasExpectedDateRangeAndCounts` depended on a private owner fixture; its absence in a clean worktree is not a demonstrated production import/saving regression. Normal coverage now decodes/imports a fictional two-day archive and checks dates, counts and all nine exact field values. The private metadata test uses the same `JOURNAL_VERIFY_PRIVATE_ARCHIVE` opt-in gate/name as PR #6 and skips before bundle lookup or read. No personal archive contents were accessed/copied; no production archive/import behavior is changed.

This touches the same archive-test region as PR #6. Preserve its disabled-bootstrap regression and this synthetic test plus the identical opt-in gate when integrating; do not choose one whole-file version and lose the other coverage. PR #6 remains required for actual Release resource exclusion; a test gate is not a packaging fix. Focused follow-up gate: 37 XCTest executed, one deliberate private opt-in skip, zero failures (`/tmp/journal-debug-consent-focused.log`). Independent read-only review found no blocker; final full offline gate passes 578 XCTest executed, one intentional private opt-in skip, zero failures, plus 11 Swift Testing (`/tmp/journal-debug-consent-full.log`). No explicit archive-method exclusion is required. Paid Live/native-network suites remain excluded; no compiler warnings, with the same 17 inherited synthetic SQLite teardown diagnostics. No production/server/schema, Release packaging, phone or paid provider behavior changed.

## Schedule withdrawal versus an in-flight refresh

Final-review finding 4579548177 confirmed that an older settings read could overwrite a successful withdrawal and suppress the next consent disclosure. Schedule mutations now invalidate older refresh revisions; refresh responses, result application and errors check that revision and owner generation. The save commits its server/cached result first, then waits for the old read and awaits a fresh read within the same operation; no detached refresh outlives the caller. Withdrawal still bypasses a busy read and local pending analysis, while saved local evidence stays intact. The synthetic SDK regression suspends an enabled settings response, saves withdrawal, releases the old response and requires a fresh read with consent still absent. An initial detached-refresh version passed 23 focused tests but the broad suite exposed a late request after fixture transport invalidation. The awaited revision passes the full integrated offline gate: 593 XCTest cases plus 11 Swift Testing cases, with one owner-private archive metadata case intentionally skipped (594 XCTest listed); no failures or test-process restart. Evidence: `/tmp/pr-resolution-pr11-offline-awaited.log` and `.xcresult`. Final independent review of `9cd1d03` reports no major issues. No hosted migration or phone action.
