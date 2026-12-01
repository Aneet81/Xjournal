# Unapplied and superseded SQL candidates

**Document purpose:** Preserve SQL outside automatic migration discovery when it is not an independently recorded production migration. Moving a file here does not apply or discard its changes.

- `20261125000100_personal_layout.sql` remains an unapplied feature candidate. The live database has no `personal_layouts` table. Its future deployment needs its own reviewed scope; do not mark it applied to make migration checks pass.
- `20261110180639_hwmt_recovery_readiness.sql` is a superseded recovery candidate. Its receipt/readiness safeguards were incorporated into the later consent-aware and privacy-aware claim/finish implementations. Replaying the older whole-function replacements would overwrite later protections. Keep it as provenance, outside automatic execution.

The canonical deployed identities are in `supabase/migrations` and the reviewed comparison manifest is `supabase/migration-history.json`. Neither this folder nor the manifest is a deployment runner. See [current delivery](../../docs/STATUS.md) and [migration reconciliation](../../docs/SUPABASE.md#pr66-applied-migration-identity-mapping).
