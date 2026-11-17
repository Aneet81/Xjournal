# Google Sheets retirement

**Document purpose:** Explains removal of Google journal sync, retained local schema compatibility, and separate hosted Apps Script retirement. It records client verification without claiming external deployments or spreadsheets were removed.

The app no longer offers Sheets settings, imports its credentials, sends journal snapshots, or includes Apps Script deployment/repair/replay code. Supabase backup, voice organization callbacks and the HWMT background refresh remain. The existing background-task identifier stays registered; HWMT alone determines scheduling. Foreground day-end catch-up remains.

## Data compatibility

DailyEntry.lastCloudSyncAt and needsCloudSync remain in the SwiftData model with unchanged types/defaults. Existing legacy assignments remain inert; Supabase uses its own snapshots/revisions. No schema migration, journal rewrite, credential deletion or pending-data cleanup is performed. Original code remains in Git history.

## External action

Removing this client does not disable an already deployed Apps Script web app or older app builds. Its current deployment state is unverified. Separately authorized retirement would require locating the owner's Apps Script project and disabling its web-app deployments/triggers. Preserve the spreadsheet and its recovery/receipt history. No spreadsheet, hosted deployment or credentials are modified by this change.

## Verification

Simulator unit/UI targets compile. Offline run: 673 XCTest cases executed, one private-metadata skip, zero failures; 11 Swift Testing cases passed. Paid Live, native Supabase and personal archive cases excluded. New tests cover retained legacy fields after persistent-store reopen, identical Supabase payload independent of those fields, and HWMT scheduling without Sheets configuration. Synthetic history/rating/Settings UI test passes; Sheets is absent and Supabase remains. Codex reviewed `c5136265b9` with no major issues; PR #29 merged as `a4b6435`. Build 42 installed in place with identity/configuration/signature checks. Physical Settings/save acceptance remains unrecorded; no external write/deployment was performed. [Review/install receipts](STATUS.md#current-delivery-baseline).
