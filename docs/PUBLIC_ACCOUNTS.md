# Public accounts — development foundation

## Scope and current reality

Passwordless email links are the chosen sign-in method for the public-account checklist. This stage prepares that path while keeping enrollment closed. It is **not a public-account launch**. Production Auth signup remains disabled; a read-only `/auth/v1/settings` check on November 10 returned `disable_signup: true` and email enabled. No settings, email templates, users, credentials, database policies or production data were changed.

The current app remains owner-only. Supabase Swift is pinned to 2.55.6; its native default is PKCE, using the existing Keychain storage and `journalvoice://auth` callback. The app uses a single shared SwiftData store and a local-owner pin. SQL RLS/RPC authorization also requires the private confirmed-owner allowlist. The separate personal dashboard continues to check `is_journal_owner` and its own confirmed-email gate. None of these is widened here.

## Implemented local behavior

- Settings uses email-link sign-in, with the existing sign-out location unchanged. The old optional numeric-code fields are removed; the internal `verifyCode` method remains compatibility code, not a new public flow.
- Email requests trim surrounding whitespace, reject obviously malformed input and explicitly send `shouldCreateUser: false`. No signup fallback exists. Request success means an email request was accepted, not that the user is signed in or backup is approved.
- Native callbacks accept only the exact app authority/path and a single nonempty PKCE code. Unrelated URLs are ignored; malformed/error-bearing callbacks display generic retry guidance without reflecting URLs, codes or provider messages.
- Valid callbacks arriving during email requests or existing backup operations occupy one in-memory slot and drain after the operation. The latest pending valid link replaces an earlier pending link; callback URLs are never persisted or logged. A successfully accepted callback is suppressed on immediate replay using an in-memory digest. Requesting another link replaces the SDK's verifier, so an older link may legitimately expire/fail.
- Explicit sign-out cancels pending/scheduled callbacks by generation and rejects callbacks while logout is in progress. Visibility and account-switch product choices are unchanged.
- Token exchange still passes through the existing owner RPC, SDK identity/generation checks and local-owner pin. Neither an unallowlisted identity nor another pinned owner can adopt/upload the local journal. Backup approval remains explicit and separate. Existing data, local saving, pause, retry, restoration and dashboard access remain intact.

## Remaining work before public enrollment

1. Design and test ordinary confirmed-user app authorization separately from owner-only dashboard/admin authorization. Prepare a separately reviewed migration with owner-scoped policies and real two-account SDK/RPC tests across every current table/function; do not globally redefine `is_journal_owner` to mean any signed-in user.
2. Provide a proven per-account local storage boundary for SwiftData, capture/outbox, audio/recovery, profile, context caches, settings and background work. Decide how existing device-local records are claimed without uploading another person's data. The current pin rejects a different owner; it is not a full multi-account storage implementation. Existing local views remain accessible after sign-out as before, so this stage makes no public multi-account privacy guarantee.
3. Obtain product decisions on sign-out visibility and account switching. Neither is decided or newly enabled here. Also define first-account onboarding, restore/initial-upload consent and account/data deletion separately before release.
4. Review email delivery quotas/SMTP, confirmation templates, callback allowlist, abuse/rate limits and real-device Keychain/cold-start delivery. Do not promise free unlimited email delivery. Keep the established project callback; no template/Site URL changes are made in this stage.
5. After local/independent review and separate explicit approval, deploy any needed backend migration/configuration and verify hosted two-account isolation. Enabling signup requires its own explicit production approval. Only then install/test through the verified backup, idle-phone and advance-notice workflow. Merge remains a separate approval.

## Verification and rollback

Synthetic tests intercept the actual pinned SDK using URLProtocol: request body/redirect/PKCE, no implicit creation, callback success across recreated SDK clients sharing test storage, no auto-upload approval, replay, malformed/error URLs, server expired/reused-code response, separate owner/pin rejection, held-request callback delivery, rate-limit privacy and suspended logout. This is not proof of an actual process restart, Keychain persistence, email delivery, public RLS or physical-phone acceptance.

Rollback before rollout is the task-branch diff; no schema or data conversion is introduced. No production deploy, migration, signup activation, installation, paid model call or merge occurs in this stage. [Verification evidence](VERIFICATION.md#email-link-account-foundation).

Official references: [passwordless email](https://supabase.com/docs/guides/auth/auth-email-passwordless), [Swift OTP request](https://supabase.com/docs/reference/swift/auth-signinwithotp). The method name OTP also sends email links; disabling automatic creation is explicit, not implied by the email UI. Current upstream docs/changelog and the pinned SDK source were checked; no dependency upgrade was needed.
