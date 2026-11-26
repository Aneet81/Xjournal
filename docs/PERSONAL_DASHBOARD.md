# Personal dashboard

**Document purpose:** Explains the separate read-only owner web dashboard, authentication, metadata projections, and test/deployment procedure. It cannot establish phone activity, unsent local state, or native-app acceptance.

`admin/` is a static, read-only personal overview for the existing owner account. It is separate from the iPhone build and uses Vercel Hobby for personal, noncommercial use. No AI request, paid plan, new table, new permission or phone telemetry is introduced.

The owner has now requested app-level administration with private journal contents excluded. The original account overview below is the historical baseline; it does not satisfy that request. [Current work and delivery](STATUS.md#multi-user-account-and-operator-build), [required scope](../REQUIREMENTS.md#enrollment-and-app-administration).

## Historical baseline

The November 10 implementation used the signed-in account's Auth/RLS and metadata filters for a personal save/job overview. It did not manage application users or provide an administrator role. Its synthetic and hosted evidence remains in [Status](STATUS.md#personal-dashboard--deployed-live-owner-sign-in-pending). That historical scope does not override the current app-level request.

The current replacement contract, authorization limits and reproduction commands are in [App administration](APP_ADMINISTRATION.md). The old eight-case personal-dashboard HTML harness has been replaced by operator RPC, SQL and real-browser tests; do not use the old reproduction procedure for the current code.
