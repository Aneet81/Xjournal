# Shared journal reading contract

**Document purpose:** Defines the authenticated native day/session reading response, source attribution, bounds, and consistency limits. It is a client contract, not a public remote-agent endpoint or a cloud-completeness guarantee.

`SupabaseBackup.readJournal(.day("2026-11-05"))` or `.session(UUID)` returns a Codable `JournalReadResult`, version 1, using the already authenticated app owner. It shares `readJournalMemory` and `DayMemoryReader` with active Talk recall (`readDayMemory`). This is a native application/client interface, not a new public HTTP endpoint, agent credential or unrestricted SQL tool. Authorized native integration callers exercise it through the actual Swift SDK.

The response contains:

- `day` and optional `selectedSessionID`. Journal fields and HWMT findings always describe the whole named day, not only the selected session.
- `sessions`, ordered by recorded start time and stable session identity. Each has its stable ID, source kind, compact revision where available, capture state, confirmed closure, independently supported organization flag and ordered turns. Turns contain ordinal, speaker, original text and available timing; no caption/proof collection is introduced. Natural repeated speech stays distinct.
- `journal`, `findings` and `sources`, carrying existing source attribution. Assistant dialogue and AI findings remain separate from user journal facts. Unconfirmed recovered text is not promoted to confirmed evidence.
- `issues`, plus explicit `localPendingState` and `consistency` limits. A cloud read cannot establish whether another phone has newer unsent speech. Multiple SELECTs do not constitute a transactionally consistent snapshot across all tables.

Session lookup checks the compact owner/session key first, then the retained legacy metadata key, to resolve a trustworthy local journal day. It then uses the shared day reader and narrows dialogue/evidence to that session. A historical session available only inside a daily projection must be requested by date; no archive-wide scan guesses its date. Missing sessions are errors, not fabricated empty conversations. Empty date reads retain the existing missing-journal/session/findings warnings. Session requests can therefore read the rest of the same day's records internally; they do not download the whole archive.

All queries use owner filters and existing RLS. SDK owner and generation are checked before and after asynchronous work; cancellation and account changes fail the operation. Unknown/conflicting dialogue proof fails the structured response rather than hiding a source. Existing Talk evidence fallback still retains independently valid journal fields and explicit warnings.

Reads allow pages of at most 500 rows, at most 20,000 aggregate rows and 16 MiB of encoded records per request. Exceeding a bound fails visibly without returning a truncated result or removing saved data. These are application work/payload bounds, not a database scan cap or streaming HTTP memory limit. No model request, write, restore or local journal fallback occurs.

Verification: final offline suite 478 XCTest + 11 Swift Testing; four real local Auth/PostgREST/Swift SDK cases pass (including the approved profile-backup acceptance). The compact case checkpoints 191 captions into two same-day rows, reads the day and one session, rejects a missing session, restores and retains repeated/late speech. Focused cases cover chronological session ordering, provisional/organization uncertainty, encoding round-trip, oversized response rejection and SDK-owner replacement before dispatch. Hosted new-contract and physical spoken acceptance remain unverified. No new backend schema is required.
