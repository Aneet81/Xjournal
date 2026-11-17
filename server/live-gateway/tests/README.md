# Disposable real SQL/Auth regression gate

**Document purpose:** Explains how to reproduce the disposable local SQL/Auth gateway regression gate and its safety limits. Local synthetic results do not prove hosted deployment, provider behavior, or physical-phone acceptance.

`run_local_session_sql.py` starts only local PostgreSQL, GoTrue Auth and PostgREST, using existing native binaries. It creates synthetic accounts in a separate empty database, loads the app's exact owner lookup/hardening function DDL with synthetic allowlist entries, then applies the unchanged session-check SQL candidate. `local_session_checks.mjs` exercises the real Auth adapter/gateway with a loopback synthetic provider: no OpenAI call, audio or phone.

Current repeatable command on this Mac:

```sh
python3 server/live-gateway/tests/run_local_session_sql.py \
  --disposable \
  --binary-root /tmp/journal-native-home/cache/stack/slim-services \
  --seed-status /tmp/journal-legacy-fresh-status.json
```

The cache currently lacks the CLI `supabase-postgres-start` wrapper and `postgres.bki`; fresh CLI/initdb startup fails. The explicit seed fallback uses a **stopped marked synthetic cluster**, starts it on a new loopback port with a private HBA file, and adds a distinct test database and new test-only roles. It does not alter existing passwords or load the candidate into an existing database. It requires a temporary native cache datadir, no postmaster/recovery marker or existing PostgreSQL process, literal loopback/postgres seed metadata and only synthetic Auth users. Source seed Auth-row fingerprints must match after the test. This is not a wholly fresh cluster or a production target. With a complete cache, omit `--seed-status` to initialize a wholly new cluster.

All selected binaries must already exist and be unambiguous; there is no download/install. The runner sanitizes inherited environment, uses fixed loopback targets and maps only the exact Auth/RPC paths. Proxy variables are defense in depth, **not** an OS firewall/network-isolation guarantee. No production CLI profile/key is used. Temporary fixture keys are generated only for local services; never paste or commit fixture/status files.

The gate creates/owns both candidate functions under a test NOSUPERUSER BYPASSRLS role with explicit schema/function/table access, against RLS-enabled Auth users/sessions. This mirrors the observed hosted definer privilege model without changing hosted roles. The gate checks actual RPC/role grants, lack of direct authenticated Auth-session table reads, JWT/session expiry, other-owner/anonymous/mismatched claims, real refresh/global logout/re-login, active-call revocation, same-owner different-login fencing, ban/unban with in-flight result withholding, and soft deletion. PostgREST may accept an expired token within clock tolerance; the SQL must still return no grant. Owned services stop in `finally`. New test databases/roles and private files remain for review; no existing fixture is dropped.

A successful `report.json` contains binary versions/hashes, SQL hash, seed usage, database identity and stopped-service status, with no tokens/passwords. Its neighboring fixture/log files are private and must stay outside Git. This verifies the inspected local versions only; production Auth schema/configuration/function ownership, hosted proxy/TLS, native WebSocket/phone acceptance and deployment approval remain separate.
