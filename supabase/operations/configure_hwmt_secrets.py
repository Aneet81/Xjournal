#!/usr/bin/env python3
"""Explicit operator step after Supabase CLI login. Never prints secret values.
Run only after reviewing/authorizing the HWMT backend deployment. Uses the already
approved project OpenAI key; this does not start cron or enable any owner schedule.
"""
import argparse
import os
from pathlib import Path
import secrets
import subprocess
import tempfile

p = argparse.ArgumentParser()
p.add_argument('--cli', required=True)
p.add_argument('--env-file', required=True)
p.add_argument('--project', default='jkftnlojybmfasszikbx')
a = p.parse_args()
if a.project != 'jkftnlojybmfasszikbx':
    raise SystemExit('Unexpected project; review the deployment target first')
key = None
for line in Path(a.env_file).read_text().splitlines():
    if line.startswith('OPENAI_API_KEY='):
        key = line.split('=', 1)[1].strip().strip('"\'')
if not key or not key.startswith('sk-') or any(x in key for x in '\r\n\x00'):
    raise SystemExit('A valid existing OPENAI_API_KEY is required')
os.umask(0o077)
with tempfile.TemporaryDirectory(prefix='journal-hwmt-secrets-') as tmp:
    folder = Path(tmp)
    def run(args, name):
        with (folder / name).open('w') as log:
            result = subprocess.run([a.cli, *args], stdout=log, stderr=log)
        if result.returncode:
            raise SystemExit(f'{name} failed; private output was not displayed. Check CLI login/permissions before retrying.')
    # Refuse to replace an existing live runner secret implicitly.
    check = folder / 'check.sql'
    check.write_text("do $$begin if exists(select 1 from vault.secrets where name='hwmt_runner_secret') then raise exception 'Runner secret already exists; explicit rotation required';end if;end $$;")
    run(['db', 'query', f'--remote={a.project}', '--file', str(check), '--yes'], 'vault-check')
    runner = secrets.token_urlsafe(48)
    env = folder / 'secrets.env'
    env.write_text(f'OPENAI_API_KEY={key}\nHWMT_RUNNER_SECRET={runner}\n')
    run(['secrets', 'set', f'--remote={a.project}', '--env-file', str(env), '--yes'], 'edge-secrets')
    sql = folder / 'vault.sql'
    sql.write_text("select vault.create_secret('" + runner + "','hwmt_runner_secret');")
    run(['db', 'query', f'--remote={a.project}', '--file', str(sql), '--yes'], 'vault-secret')
print('Backend secrets configured. Cron and per-owner schedule remain separate activation steps.')
