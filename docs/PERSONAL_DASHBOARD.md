# Personal dashboard

**Document purpose:** Explains the separate read-only owner web dashboard, authentication, metadata projections, and test/deployment procedure. It cannot establish phone activity, unsent local state, or native-app acceptance.

`admin/` is a static, read-only personal overview for the existing owner account. It is separate from the iPhone build and uses Vercel Hobby for personal, noncommercial use. No AI request, paid plan, new table, new permission or phone telemetry is introduced.

## Access and data

The official Supabase JS SDK is vendored at pinned version 2.119.0; registry SHA-512 provenance and MIT license are alongside it. `config.js` contains only the intentionally public project URL/publishable key. Never add a secret/service-role key. Email-link requests use `shouldCreateUser:false` and the exact deployed dashboard redirect. The browser SDK consumes the returned session and removes credentials from the fragment; expired/invalid callbacks give retry feedback. Customer signup is independent of this dashboard gate. Production Site URL is the dashboard HTTPS origin and the exact URL is allowlisted alongside the preserved `journalvoice://auth` route. No wildcard is added. Tokens live in tab sessionStorage, never logs or URLs. The server-validated user and separate `is_legacy_dashboard_user` candidate RPC gate reads; the retained private approved-email list restricts this legacy dashboard even when verified-email customer registration is activated. A missing RPC denies access. every query also filters `user_id`, with existing RLS authoritative. Signing out is local to this dashboard and does not sign out the phone.

Read projections: exact counts of session_conversations, journal_entries, daily_findings; exact failed/held hwmt_backend_jobs count; latest 50 session metadata records (day, revision, server update, state projected from JSON); latest 50 job metadata records; existing backend schedule. No transcript, journal wording, profile statement or audio is requested. Findings count means days with records, not necessarily nonempty categories. Failed/held count includes historical jobs, not only current-day jobs.

This is a personal overview, not a global multiuser administration service. No Auth admin endpoint, privileged key, remote diagnostic uploader or heartbeat. Phone activity remains explicitly not reported. Polling is 15 seconds while the page is visible, with one request group at a time, 20-second timeout and generation/abort guards. An error retains the last successful same-owner snapshot with a stale label; independent reads are not an atomic snapshot. Offline phone changes appear only after existing sync succeeds.

## Run and verify

`python3 scripts/serve_admin_fixture.py --port 8765` serves the actual SDK/app against synthetic Auth/PostgREST. Open localhost:8765; any email uses synthetic requests only; `/__magic.html` supplies a synthetic email callback. `/__tests.html` runs eight contract cases. Control failure, delayed responses and nonowner gate via the JSON path documented in that script; `/__report` contains synthetic request assertions. These routes/files are outside the deployed `admin` root. No real OTP is sent by this harness.

Deploy the existing repository's `admin` root with framework Other, no build command, output `.`. No Node install or build service is required. `vercel.json` sets a restricted CSP, no-store, no-referrer, nosniff and denies microphone/camera/location. The default Supabase sender currently uses link-only emails; do not assume requesting OTP sends a visible numeric code. Production sign-in must be completed by the owner in the browser, never by copying codes into chat. The public login shell is not confidential; data access requires Supabase Auth/RLS. No paid Vercel protection add-on is used.

Rollback by reverting the focused dashboard commit or rolling back/removing its Vercel deployment. No database rollback/data mutation is needed. Never expose private fixtures/backups in the web root. Hosting acceptance and real owner sign-in remain separate from synthetic checks; see Status.
