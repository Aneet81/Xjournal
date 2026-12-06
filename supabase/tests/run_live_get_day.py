#!/usr/bin/env python3
"""Own a fresh loopback PostgreSQL cluster and replay tracked SQL for get_day tests.

Uses existing --bin binaries, no downloads/hosted credentials or project commands.
Keeps synthetic evidence and stops only the process started here.
"""
import argparse, os, socket, subprocess, tempfile, time
from pathlib import Path

p = argparse.ArgumentParser()
p.add_argument('--disposable', action='store_true')
p.add_argument('--bin', type=Path, required=True)
p.add_argument('--psql', type=Path, help='Existing libpq client when server package omits psql')
a = p.parse_args()
if not a.disposable:
    raise SystemExit('Explicit disposable confirmation required')
root = Path(__file__).resolve().parents[2]
binary = a.bin.resolve()
for name in ['initdb', 'postgres']:
    if not (binary / name).is_file():
        raise SystemExit('Missing existing PostgreSQL binary: ' + name)
client = (a.psql or binary / 'psql').resolve()
if not client.is_file():
    raise SystemExit('Missing existing PostgreSQL client')
work = Path(tempfile.mkdtemp(prefix='xjournal-get-day-sql-', dir='/private/tmp'))
work.chmod(0o700)
(work / '.journal-disposable-test').write_text('Synthetic get_day only')
with socket.socket() as s:
    s.bind(('127.0.0.1', 0))
    port = s.getsockname()[1]
env = {k: v for k, v in os.environ.items() if not k.startswith('PG')}
env.update(PGHOST='127.0.0.1', PGPORT=str(port), PGUSER=os.environ.get('USER', 'aneetkc'),
           PGDATABASE='postgres', PGCONNECT_TIMEOUT='2', PSQL_HISTORY='/dev/null')

def command(args, **kwargs):
    return subprocess.run(args, capture_output=True, text=True, check=True, env=env, **kwargs)

def sql(body):
    try:
        return command([str(client), '-XqAt', '-v', 'ON_ERROR_STOP=1'], input=body, timeout=90).stdout
    except subprocess.CalledProcessError as error:
        (work / 'sql-error.log').write_text(error.stderr)
        raise RuntimeError('Synthetic SQL failed; inspect local sql-error.log') from None

process = None
with (work / 'postgres.log').open('w') as log:
    try:
        command([str(binary / 'initdb'), '-D', str(work / 'data'), '--auth=trust', '--no-locale', '--encoding=UTF8'], timeout=30)
        process = subprocess.Popen([str(binary / 'postgres'), '-D', str(work / 'data'), '-h', '127.0.0.1',
                                   '-p', str(port), '-k', str(work), '-c', 'shared_preload_libraries='], env=env, stdout=log, stderr=log)
        for _ in range(100):
            try:
                if sql('select 1').strip() == '1':
                    break
            except RuntimeError:
                time.sleep(.1)
        else:
            raise RuntimeError('Owned PostgreSQL did not start')
        sql("""create role anon;create role authenticated;create role service_role bypassrls;
          create schema extensions;create schema auth;
          create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
          create table auth.sessions(id uuid primary key,user_id uuid references auth.users(id),not_after timestamptz);
          create function auth.uid() returns uuid language sql stable as $$select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$;
          create function auth.jwt() returns jsonb language sql stable as $$select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;
          grant usage on schema auth,public to anon,authenticated,service_role;
          alter default privileges in schema public grant all on tables to anon,authenticated,service_role;
          alter default privileges in schema public grant execute on functions to anon,authenticated,service_role;""")
        for file in sorted((root / 'supabase/migrations').glob('*.sql')):
            if file.name.endswith('_journal_embedding_pipeline.sql'):
                continue  # No vector dependency is needed for a canonical journal read.
            if file.name.endswith('_live_get_day.sql'):
                candidate = file.read_text().removeprefix('begin;').rsplit('commit;', 1)[0]
                sql('begin;' + candidate + ';rollback;')
                if sql("select to_regprocedure('public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text)') is null").strip() != 't':
                    raise RuntimeError('Candidate rollback retained the reader')
            sql(file.read_text())
        print('PASS tracked migration chain (vector pipeline excluded)', flush=True)
        for name in ['shared_text_request_admission.sql', 'durable_journal_services.sql', 'voice_allowances.sql']:
            sql((root / 'supabase/tests' / name).read_text())
            print('PASS existing SQL regression ' + name, flush=True)
        env.update(JOURNAL_GET_DAY_SQL='1', JOURNAL_DISPOSABLE_DIR=str(work), PSQL_BINARY=str(client))
        try:
            result = command(['node', '--test', 'server/live-gateway/get-day.integration.test.mjs'], cwd=root, timeout=90)
        except subprocess.CalledProcessError as error:
            (work / 'integration.log').write_text(error.stdout + error.stderr)
            raise RuntimeError('Local integration failed; inspect integration.log') from None
        (work / 'integration.log').write_text(result.stdout + result.stderr)
        print(result.stdout, flush=True)
    finally:
        if process is not None:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=10)
        print('Synthetic evidence: ' + str(work), flush=True)
