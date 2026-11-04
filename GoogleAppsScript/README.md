# Journal Voice Google sync

Current server contract. Read [AGENTS](../AGENTS.md) for repository/privacy rules, [Architecture](../docs/ARCHITECTURE.md) for the app queue, [Requirements](../REQUIREMENTS.md) for owner constraints and [Status](../docs/STATUS.md) for last live verification. Supabase is requested but does not replace this implementation yet. Deployed server/version/credentials have not been rechecked in the November 1 documentation audit.

`JournalSync.gs` is the credential-free, tested server body. In the Apps Script editor, retain the owner's existing `SYNC_TOKEN` and `SPREADSHEET_ID` declarations above it. Never commit their values. Save, then edit the existing deployment and select **New version**; saving alone does not update its `/exec` URL. Preserve existing execute-as/access settings.

## Owner pause

Google Sheets sync is paused by the owner until explicit resume. The app defaults to paused, guards its shared queue (including reopening, Done and background calls), and cancels pending nightly requests. Settings → Google Sheet offers explicit Resume; saving connection details does not resume. Keep all pending snapshots, credentials and existing rows. Supabase is independent and continues. Do not perform server replay/write checks during this pause.

## Contract

- The app sends all nine saved fields plus the date, optional rating, token, and submission ID. Partial requests are rejected rather than clearing unrelated sections.
- The date is a valid `yyyy-MM-dd` key. Look up existing rows using normalized displayed dates, including ISO archive text and this en_US workbook's `MM/dd/yy` dates. Do not use `instanceof Date` or generic locale-dependent parsing to decide row identity.
- One script lock covers date lookup, row update, and receipt logging. No existing date means create a row; an existing date means replace its full snapshot. Do not append the whole snapshot's journal text to itself.
- Successful replies include the submitted date and row. Exact retries do not rewrite a newer snapshot. Search submission IDs only in the log's ID column and confirm the logged date. If the backed-up row is missing, restore it instead of falsely acknowledging it.
- App revision IDs include a length-delimited content hash and update timestamp; same-millisecond edits cannot collide. No token or plaintext journal text is included in IDs.
- Invalid dates, empty/wrong tokens, incomplete snapshots, and invalid ratings fail before writes. Journal text beginning with `=` is escaped so it does not execute as a formula.

## Tests and verification

From repository root, run `node --test GoogleAppsScript/JournalSync.test.cjs`. Tests use built-in Node libraries and mocked Sheets; no network or private journals. See [Verification](../docs/VERIFICATION.md) for targeted app regression and isolated history/calendar UI tests. Past live receipts do not establish today's deployment or a newly saved live-talk upload.

For owner-approved live verification only, `verify_live_sync.py <private-config.json> <private-snapshot.json>` sends the same existing snapshot five times, then retries one ID and checks invalid-date/auth rejection. These private files belong under ignored `work/`, with restricted permissions. Time fields must be clock text as sent by the app, not native Sheets numeric fractions. Check the actual Sheet before and after: one row for the date, all displayed field values unchanged, and no additional day rows. Remove private test files afterward. It does add receipt records in the existing hidden Sync Log.

## Existing duplicate recovery

`RepairDuplicateDates.gs` supplies an owner-only editor function, not an HTTP endpoint. Run `repairDuplicateDates` only after the main server's date matching is fixed. It holds the same lock, copies every affected original row to a new hidden **Duplicate Recovery** tab, keeps the most recently synced complete snapshot, and removes surplus rows in descending order. Recovery copies include original row numbers. They remain in the same private workbook and can be viewed by unhiding that tab. Latest blank fields are intentional clears; never merge old text back into them automatically.

Verify recovery copies and canonical values with native Sheet reads. Historical unique dates should be untouched; the native table's range must still cover all used rows.

Historical import accepts explicit rating 0 and displays it red in the app. Server writes B:J as literal text before values, preserving original strings such as `12:50`, `1-2` and `1150.`; it must not infer AM/PM. Existing converted Sheet cells require separate verified correction.
