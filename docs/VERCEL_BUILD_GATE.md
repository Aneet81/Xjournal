# Vercel dashboard build gate

**Document purpose:** Explains the dashboard build-selection rule and its safe failure behavior. Delivery status belongs in [Status](STATUS.md#current-delivery-baseline).

The `xjournal/xjournal-admin-1` project hosts the separate admin dashboard. Its custom Ignored Build Step used to compare an empty previous-deployment SHA on a new branch, producing `fatal: bad revision` before any build.

Save the single line in [vercel_ignore_command.txt](../scripts/vercel_ignore_command.txt) as the project's custom Command. Vercel limits it to 256 characters. It holds production, main and the existing unified task branch before running [the tracked script](../scripts/vercel_ignore_build.sh). Older branches lacking that script safely skip until they incorporate it; this does not establish that their admin files are unchanged.

The script compares the previous successful deployment when that commit exists locally. A first deployment has no baseline; Vercel's shallow checkout can also omit an older baseline. In either case it builds the preview, without fetching repository history or adding credentials. Only a successful comparison proving dashboard and hosting files unchanged skips a preview. Comparison errors build previews, while production/main/the retained task-branch hold runs first and always skips.

The root [Vercel configuration](../vercel.json) explicitly publishes only `admin/`, with no install/build command, retaining the existing dashboard security headers. This prevents the repository-root Git integration from publishing other source files. Preview login remains governed by existing Supabase Auth/RLS and its current redirect allowlist; no new authentication destination or access is granted.

Run `python3 scripts/test_vercel_ignore_build.py`. Ten synthetic tests include first deployment, missing commit, a shallow checkout with no remote, existing-baseline comparison, hosting changes, publication scope/headers and production holds. Independent review of this follow-up is pending: this side conversation cannot use reviewer agents. Earlier review applies only to the earlier skip-on-missing-history version.

Recovery: if the script cannot compare safely, it already skips. To halt all automatic builds during investigation, use Vercel's “Don’t build anything” behavior; never remove production protection to make a check green. Preserve the tracked command and script together when updating branches.

Historical initial safe-skip verification on December 1: the exact 201-character command persisted after reload, with Root Directory empty (repository root). PR69 commit `968f843` triggered [attempt 2d4rHVc1PWTRndbRDG89SH8akE72](https://vercel.com/xjournal/xjournal-admin-1/2d4rHVc1PWTRndbRDG89SH8akE72), which reports GitHub SUCCESS and Vercel Canceled. Logs confirm the tracked script ran and returned zero with “comparison history unavailable; deployment remains held.” Thus the original new-branch failure is fixed, but hosted history retrieval and a genuine admin-preview build are not verified. The synthetic shallow-clone comparison passes locally. No dashboard was published; production guards were freshly read back unchanged.

Documentation review covered AGENTS, Status, Verification, the development/release workflow and historical dashboard records. Existing dashboard access, data handling and production publication boundaries are unchanged.

The owner subsequently authorized correcting the missing-baseline behavior and verifying an actual preview while keeping production held. Hosted verification of the corrected build behavior is pending.
