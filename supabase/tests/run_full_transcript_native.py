#!/usr/bin/env python3
"""Synthetic-only native check for full-transcript source/receipt races. No cleanup/deletion.
Requires the marked, unlinked /tmp native stack used by run_native_local.py.
"""
import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import time
import urllib.parse
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--disposable', action='store_true')
    parser.add_argument('--status', type=Path, required=True)
    parser.add_argument('--psql', type=Path, required=True)
    args = parser.parse_args()
    if not __debug__ or not args.disposable:
        raise SystemExit('Explicit disposable execution with assertions is required')
    assert args.status.resolve().is_relative_to(Path('/tmp').resolve())
    status = json.loads(args.status.read_text())
    root = Path(status['identity']['project_root']).resolve()
    assert root.is_relative_to(Path('/tmp').resolve()) and (root / '.journal-disposable-test').is_file()
    assert status['runtime'] == 'native'
    assert args.psql.resolve().is_relative_to(Path('/tmp').resolve())
    db = urllib.parse.urlsplit(status['env']['DB_URL'])
    assert db.hostname in ('127.0.0.1', 'localhost', '::1')
    env = dict(os.environ, PGHOST=db.hostname, PGPORT=str(db.port), PGUSER=urllib.parse.unquote(db.username),
               PGPASSWORD=urllib.parse.unquote(db.password), PGDATABASE=db.path.lstrip('/'), PGCONNECT_TIMEOUT='5', PSQL_HISTORY='/dev/null')
    command = [str(args.psql), '--no-psqlrc', '-qAt', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose']

    def sql(text, name='full_transcript_test', checked=True):
        result = subprocess.run(command, input=text, text=True, capture_output=True, env=dict(env, PGAPPNAME=name), timeout=20)
        if checked and result.returncode:
            raise AssertionError(result.stderr[-1000:])
        return result.stdout.strip() if checked else result

    def literal(value):
        return "'" + value.replace("'", "''") + "'"

    sql((Path(__file__).parent / 'full_transcript_sessions.sql').read_text())
    print('PASS: native full-transcript Unicode, replay, exact result revision, owner isolation and rollback fixture')
    owner = str(uuid.uuid4())
    email = 'transcript-race-' + uuid.uuid4().hex + '@example.invalid'
    sql('insert into auth.users(id,email,email_confirmed_at) values(' + literal(owner) + ',' + literal(email) + ',now());'
        'insert into journal_private.owner_emails values(' + literal(email) + ');')

    def tx(statement):
        return "begin; set local role authenticated; select set_config('request.jwt.claims'," + literal(json.dumps({'sub': owner, 'role': 'authenticated'})) + ',true);' + statement + 'commit;'

    def checkpoint(package, expected):
        return 'select public.checkpoint_session_conversation(' + literal(json.dumps(package)) + '::jsonb,' + str(expected) + ');'

    def receipt(sid, revision):
        body = [{'table': 'session_contributions', 'record_key': sid, 'conversation_key': sid, 'day_key': '2000-01-01', 'expected_revision': 0,
                 'payload': {'conversationID': sid, 'dayKey': '2000-01-01', 'createdAt': 210, 'sections': 'e30=', 'userWords': '', 'sourceRevision': revision}}]
        return 'select public.sync_journal_records(' + literal(json.dumps(body)) + '::jsonb);'

    journal = [{'table': 'journal_entries', 'record_key': '2000-01-01', 'day_key': '2000-01-01', 'expected_revision': 0, 'payload': {'dayKey': '2000-01-01', 'journal': 'Synthetic race fixture.'}}]
    sql(tx('select public.sync_journal_records(' + literal(json.dumps(journal)) + '::jsonb);'))

    def overlap(first, second):
        suffix = uuid.uuid4().hex[:8]
        a_name, b_name = 'full_hold_' + suffix, 'full_wait_' + suffix
        a = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=dict(env, PGAPPNAME=a_name))
        a.stdin.write(tx(first + 'select pg_sleep(1.5);')); a.stdin.close()
        try:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if sql('select count(*) from pg_stat_activity where application_name=' + literal(a_name) + " and wait_event='PgSleep'") == '1':
                    break
                time.sleep(0.02)
            else:
                raise AssertionError('First writer did not reach the barrier')
            with concurrent.futures.ThreadPoolExecutor(max_workers=1) as executor:
                future = executor.submit(sql, tx(second), b_name, False)
                waited = False
                deadline = time.monotonic() + 1
                while time.monotonic() < deadline:
                    if sql('select count(*) from pg_stat_activity where application_name=' + literal(b_name) + " and wait_event_type='Lock'") == '1':
                        waited = True; break
                    time.sleep(0.02)
                assert waited, 'No genuine parent-row contention observed'
                a.wait(timeout=10)
                assert a.returncode == 0, a.stderr.read()[-500:]
                b = future.result(timeout=10)
                assert b.returncode != 0 and '23514' in b.stderr, 'Stale source/result was not rejected'
        finally:
            if a.poll() is None:
                a.terminate(); a.wait(timeout=5)

    for source_first in (True, False):
        sid = str(uuid.uuid4())
        original = {'schemaVersion': 4, 'conversationID': sid, 'revision': 1, 'dayKey': '2000-01-01', 'startedAt': 100, 'endedAt': 200, 'state': 'interrupted', 'transcript': 'User: Again.'}
        updated = dict(original, revision=2, transcript='User: Again.\nAgain.', recoveryStartUTF8=13)
        sql(tx(checkpoint(original, 0)))
        overlap(checkpoint(updated, 1) if source_first else receipt(sid, 1), receipt(sid, 1) if source_first else checkpoint(updated, 1))
        expected = 2 if source_first else 1
        if source_first:
            sql(tx(receipt(sid, 2))); sql(tx(receipt(sid, 2)))
        actual = sql('select s.revision||\':\'||c.source_revision from public.session_conversations s join public.session_contributions c on c.user_id=s.user_id and c.session_key=s.record_key where s.user_id=' + literal(owner) + ' and s.record_key=' + literal(sid))
        assert actual == str(expected) + ':' + str(expected), actual
    print('PASS: both genuine concurrent source/receipt lock orders reject stale work and retain the exact acknowledged revision')
    print('LIMIT: isolated native backend only; synthetic race rows retained, no hosted or phone action')


if __name__ == '__main__':
    main()
