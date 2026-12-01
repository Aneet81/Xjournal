# Verified-email enrollment

**Document purpose:** Defines the verified-email admission candidate, preserved privacy boundaries, synthetic proof and separately approved production/rollback steps.

Customer intent: people create or return to an account with one email link. A confirmed active Supabase email account does not need product-owner approval. The same first-use combined consent and per-user local journal binding remain. This replaces the earlier invitation-first customer policy, while preserving separate operator authorization.

## Implementation boundary

The migration `20261127031714_verified_email_admission.sql` replaces the private customer eligibility function, retaining the public is_journal_owner compatibility wrapper and all existing user_id predicates. It checks the calling Auth row for confirmed nonempty email and rejects missing, anonymous, banned or deleted identities. Auth status is read from its server-owned row, not user-editable metadata. JSON access to optional Auth status columns keeps existing minimal synthetic schemas compatible; absent status represents no ban/deletion, while confirmation/email remain required.

No table, journal, recording, account, allowlist row, consent, policy or stored revision is rewritten. The old owner_emails list is retained as the restricted audience for the separate legacy dashboard gate and for rollback. New customers do not gain dashboard/operator access. The legacy dashboard remains own-account metadata only and is not the future app-level operator dashboard.

## Synthetic verification

The refreshed PR also tests this admission policy together with main’s embedding pipeline on real disposable PostgreSQL. Confirmed customers retain isolated journals, signup alone cannot authorize embedding, and consented service processing stays owner-scoped. The WASM admission-only suite excludes pgvector; it does not replace that full-chain database check. [Refresh evidence](VERIFICATION.md#pr59-signupembedding-refresh).

Run `PGLITE_MODULE=/absolute/path/to/pglite/dist/index.js node supabase/tests/run_verified_email_admission.mjs` against an isolated in-memory database. It applies the real migrations and verifies confirmed unlisted admission, unverified/missing/anonymous/banned/deleted rejection, two verified users’ journal isolation, unchanged policy definitions, no implicit AI/dashboard grants, transaction rollback and deployment rollback without journal changes. No network or real identity/content is used.

The existing SQL suites’ inadmissible-user fixtures now use unconfirmed identities. Their approved A/B cross-user cases remain confirmed; the new suite specifically verifies confirmed users outside the historical list. `node scripts/test_dashboard_admission.mjs` executes the actual dashboard authorization code with DOM/Auth seams and proves missing/denied separate gates never load metadata. Existing native account/consent UI tests retain the same production path with simple email wording.

## Production rollout and rollback contract

The owner subsequently approved this rollout; [Status](STATUS.md#verified-email-enrollment) owns current deployment/configuration and deferred real-email acceptance. Future rollback, configuration or unrelated deployment still needs its concrete authorization.

1. Inspect current Auth signup, confirmed-email and exact mobile redirect settings, schema/function fingerprints and deployment identities. The pre-rollout November 26 read-only settings check showed disable_signup=true, email enabled and mailer_autoconfirm=false; this is historical preflight, not the current signup state. Production SMTP delivery/limits (including ability to send to non-project-team customers), exact redirect allowlist and hosted function/schema state still require their own preflight. Confirm email delivery/abuse/cost controls and applicable release gates before public activation. Obtain a narrowly scoped metadata/schema checkpoint and existing approved rollback safeguards; no phone-data copy or journal export is needed for this additive function-only candidate.
2. Deploy the updated legacy dashboard gate first. Its new RPC does not yet exist, so the old dashboard temporarily fails closed. Confirm the old hosted dashboard no longer calls customer admission before widening that helper. A cached old browser tab may still run old code; its access remains confined to its own user_id by unchanged RLS and exposes no operator actions or other users’ journals.
3. Apply exactly the reviewed migration, leaving owner_emails and customer content untouched. Verify existing approved and confirmed unlisted synthetic users, unconfirmed denial, A/B RLS and separate dashboard denial with exact cleanup scope. No claim of production verification is made by local tests.
4. Enable public Auth registration only with separately approved concrete configuration. Require email verification and preserve exact journalvoice://auth redirect, per-user consent, account isolation and separate administrator permissions. Install/distribute the native wording update through its own approved release path. Existing app code already requests shouldCreateUser=true; a fresh-account journey must be verified end to end.

Rollback: separately approve disabling public registration if it was enabled; apply `supabase/operations/rollback_verified_email_admission.sql` while the new dashboard is still deployed (its dropped RPC fails closed), then restore the old dashboard build. It restores manual-list customer admission and removes only the new helper functions. New customers lose cloud admission until restored, but their Auth accounts and all journals/consent/local work remain intact. Rollback does not unsend email, undo provider work or delete new accounts/data. Do not remove retained list rows or assume restoring restrictions reverses all runtime effects.

[Current delivery and remaining gates](STATUS.md#verified-email-enrollment).

The independent app-admin work must use explicit operator roles and Auth-level customer suspension. Removing an email from the retained legacy dashboard list no longer revokes customer admission; it changes only that old dashboard audience. Suspension must also coordinate existing scheduled-AI consent and account-deletion controls; Auth admission denial alone does not withdraw a prior service-only schedule grant. Reconcile that contract before integrating the separate administrator PR.

The eligibility change applies to authenticated server admission. It does not erase or reassign the existing same-account cached local store; offline journal preservation and full same-phone switching limits remain unchanged.

Known existing error-message limit: a refused eligibility check still shares the native differentOwner error with actual session/store mismatch, so a banned/unverified account may see an account-mismatch explanation. Admission remains denied. This candidate simplifies normal signup wording but does not claim a complete auth-error redesign.
