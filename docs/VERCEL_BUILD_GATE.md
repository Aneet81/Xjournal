# Vercel dashboard build gate

**Document purpose:** Explains the dashboard build-selection rule and its safe failure behavior. Delivery status belongs in [Status](STATUS.md#current-delivery-baseline).

The `xjournal/xjournal-admin-1` project hosts the separate admin dashboard. Its custom Ignored Build Step used to compare an empty previous-deployment SHA on a new branch, producing `fatal: bad revision` before any build.

Save the single line in [vercel_ignore_command.txt](../scripts/vercel_ignore_command.txt) as the project's custom Command. Vercel limits it to 256 characters. It holds production, main and the existing unified task branch before running [the tracked script](../scripts/vercel_ignore_build.sh). Older branches lacking that script safely skip until they incorporate it; this does not establish that their admin files are unchanged.

The script uses an available previous deployment commit, otherwise the branch's common ancestor with main. It fetches missing main/history when necessary, including shallow clones. A real admin difference permits a preview; unchanged admin files skip. Unavailable history or comparison errors safely skip instead of failing or publishing. Production publication remains subject to separate approval; do not bypass the hold with a manual deployment.

Run `python3 scripts/test_vercel_ignore_build.py`. Eight synthetic Git tests exercise missing/invalid previous SHA, full branch comparison, existing deployment comparison, production and branch holds, unavailable history, shallow ancestry, the exact dashboard command and older branches without the script. Independent review found no blocker. App builds and paid AI tests are unnecessary for this setting-only change.

Recovery: if the script cannot compare safely, it already skips. To halt all automatic builds during investigation, use Vercel's “Don’t build anything” behavior; never remove production protection to make a check green. Preserve the tracked command and script together when updating branches.

Hosted verification is pending a saved-command readback and a fresh PR69 Git-triggered attempt. A canceled build is expected for this documentation/script-only branch; it does not test dashboard application functionality or publish a new dashboard.

Documentation review covered AGENTS, Status, Verification, the development/release workflow and historical dashboard records. Existing dashboard access, data handling and production publication boundaries are unchanged.
