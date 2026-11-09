#!/usr/bin/env python3
"""Synthetic-only native Supabase Auth/REST and multi-connection PostgreSQL gate.

Requires an explicitly disposable, unlinked CLI native stack under /tmp. Never use
production credentials. Status JSON stays outside the repository and is not logged.
Example:
  python3 supabase/tests/run_native_local.py --disposable \
    --status /tmp/journal-native-status.json --psql /tmp/.../bin/psql
A marker .journal-disposable-test must exist at status.identity.project_root.
The caller owns starting/stopping the CLI stack. No cleanup/deletion is performed.
With --rest-binary only the spawned direct REST child stops automatically.

Tested bootstrap (CLI v3.0.0; download official darwin_arm64 archive and verify
its SHA256 against the same release's checksums.txt before running it):
  export SUPABASE_HOME=/tmp/journal-native-home SUPABASE_EXPERIMENTAL_STACK=1
  /tmp/journal-native-cli/supabase init --workdir /tmp/journal-auth-stack
  /tmp/journal-native-cli/supabase --workdir /tmp/journal-auth-stack start \
    --stack journal-saving-gate --runtime native --preparation on-demand \
    --exclude realtime,storage,functions,studio,mail,analytics,pooler
  touch /tmp/journal-auth-stack/.journal-disposable-test
  umask 077
  /tmp/journal-native-cli/supabase --workdir /tmp/journal-auth-stack status \
    --stack journal-saving-gate --output-format json > /tmp/journal-native-status.json
  python3 supabase/tests/run_native_local.py --disposable \
    --status /tmp/journal-native-status.json --psql /tmp/.../bin/psql \
    --rest-binary /tmp/.../bin/postgrest
  /tmp/journal-native-cli/supabase --workdir /tmp/journal-auth-stack stop \
    --stack journal-saving-gate
Find both binaries under $SUPABASE_HOME/cache/stack/slim-services/{service}/.
The CLI verifies the locked native service archives. Keep status JSON private.
A rerun requires --reuse-disposable and an unchanged migration fingerprint.

"""
import argparse
import atexit
import concurrent.futures
import datetime as dt
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import signal
import sys
import threading
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

from local_sdk_test_gate import ResponseGate

ROOT = Path(__file__).resolve().parents[2]


def literal(value):
    return "'" + value.replace("'", "''") + "'"


def require(condition, message):
    if not condition:
        raise SystemExit('Safety gate: ' + message)


def main():
    if not __debug__:
        raise RuntimeError('Run without Python optimization: safety and test assertions must remain enabled')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--disposable', action='store_true', help='Confirm this is a disposable synthetic-only local stack')
    parser.add_argument('--status', type=Path, required=True)
    parser.add_argument('--psql', type=Path, required=True)
    parser.add_argument('--retirement', action='store_true', help='Apply final retirement after historical synthetic fixtures, before SDK serving')
    parser.add_argument('--reuse-disposable', action='store_true', help='Reuse only this marked synthetic stack with an unchanged migration fingerprint')
    parser.add_argument('--rest-url', help='Optional already-running direct loopback PostgREST URL')
    parser.add_argument('--rest-binary', type=Path, help='Optional checksummed native PostgREST binary under /tmp; owned child stops automatically')
    parser.add_argument('--rest-port', type=int, default=54350, help='Unused loopback port for --rest-binary')
    parser.add_argument('--serve-sdk', action='store_true', help='Keep an owned loopback Auth/REST gateway alive for a separate SDK test')
    parser.add_argument('--sdk-port', type=int, default=54351)
    parser.add_argument('--sdk-fixture-out', type=Path, help='Private /tmp credentials and native-shaped synthetic fixture for SDK integration')
    args = parser.parse_args()
    require(args.disposable, 'Explicit --disposable is required')
    if args.retirement:
        require(args.serve_sdk, '--retirement requires --serve-sdk for authenticated final-schema checks')
    if args.serve_sdk:
        require(args.rest_binary is not None, 'SDK serving must own its direct REST child')
        require(args.sdk_fixture_out is not None and args.sdk_fixture_out.resolve().is_relative_to(Path('/tmp').resolve()), 'SDK fixture must be private under /tmp')
        require(1024 <= args.sdk_port <= 65535 and args.sdk_port != args.rest_port, 'SDK gateway requires a distinct unprivileged port')
    require(args.status.resolve().is_relative_to(Path('/tmp').resolve()), 'Status must remain under /tmp')
    status = json.loads(args.status.read_text())
    project = Path(status['identity']['project_root']).resolve()
    require(project.is_relative_to(Path('/tmp').resolve()) and (project / '.journal-disposable-test').is_file(), 'Disposable /tmp marker required')
    require(status['runtime'] == 'native', 'This gate supports the inspected native runtime only')
    config = status['env']
    api = config['API_URL'].rstrip('/')
    require(not (args.rest_binary and args.rest_url), 'Choose --rest-binary or --rest-url, not both')
    require(1024 <= args.rest_port <= 65535, 'Direct REST port must be an unprivileged TCP port')
    if args.rest_binary:
        require(args.rest_binary.resolve().is_relative_to(Path('/tmp').resolve()) and args.rest_binary.is_file(),
                'Use only the inspected temporary official REST binary')
    rest_api = 'http://127.0.0.1:' + str(args.rest_port) if args.rest_binary else args.rest_url.rstrip('/') if args.rest_url else None
    if rest_api:
        require(urllib.parse.urlsplit(rest_api).hostname in ('localhost', '127.0.0.1', '::1'), 'Direct REST must be loopback')
    database = urllib.parse.urlsplit(config['DB_URL'])
    require(urllib.parse.urlsplit(api).hostname in ('localhost', '127.0.0.1', '::1'), 'API must be loopback')
    require(database.hostname in ('localhost', '127.0.0.1', '::1'), 'Database must be loopback')
    env = dict(os.environ, PGHOST=database.hostname, PGPORT=str(database.port),
               PGUSER=urllib.parse.unquote(database.username or ''),
               PGPASSWORD=urllib.parse.unquote(database.password or ''), PGDATABASE=database.path.lstrip('/'),
               PGCONNECT_TIMEOUT='5', PSQL_HISTORY='/dev/null')
    command = [str(args.psql), '--no-psqlrc', '-qAt', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose']

    def sql(statement, name='journal_gate_admin', checked=True):
        result = subprocess.run(command, input=statement, text=True, capture_output=True,
                                env=dict(env, PGAPPNAME=name), timeout=20)
        if checked and result.returncode:
            raise AssertionError('Local SQL failed: ' + result.stderr[-1800:])
        return result.stdout.strip() if checked else result

    def http(path, body=None, token=None, discard=False):
        headers = {'apikey': config['ANON_KEY'], 'Content-Type': 'application/json'}
        if token:
            headers['Authorization'] = 'Bearer ' + token
        target = rest_api + path.removeprefix('/rest/v1') if rest_api and path.startswith('/rest/v1') else api + path
        request = urllib.request.Request(target, data=json.dumps(body).encode() if body is not None else None, headers=headers)
        try:
            response = urllib.request.urlopen(request, timeout=90)
            code = response.status
            if discard:
                response.close()  # Intentionally lose the receipt after the committed HTTP response headers.
                return code, None
            return code, json.load(response)
        except urllib.error.HTTPError as error:
            try:
                payload = json.load(error)
            except (ValueError, UnicodeError):
                payload = {}
            return error.code, payload

    code, _ = http('/auth/v1/health')
    assert code == 200, f'Local Auth health failed ({code})'
    print('PASS: native Auth service healthy')
    # Inspect only aggregate safety metadata; never print account addresses or app payloads.
    synthetic = r'^journal-(owner|other)-[a-f0-9]{12}@example[.]invalid$'
    require(sql('select count(*) from auth.users where email is null or email !~ ' + literal(synthetic)) == '0',
            'Auth contains users outside this synthetic gate')

    # Refuse an existing application dataset. This harness never clears data to make tests pass.
    existing = sql("select coalesce((select count(*)::text from information_schema.tables where table_schema='public' and table_name='journal_entries'),'0')")
    migrations = sorted(m for m in (ROOT / 'supabase/migrations').glob('*.sql') if not m.name.endswith('_retire_legacy_voice_storage.sql'))
    fingerprint = {m.name: hashlib.sha256(m.read_bytes()).hexdigest() for m in migrations}
    marker = project / '.journal-gate-migrations.json'
    if existing == '0':
        for migration in migrations:
            sql(migration.read_text())
        marker.write_text(json.dumps(fingerprint, sort_keys=True))
        print('PASS: current migrations applied only to fresh local test database')
    else:
        require(args.reuse_disposable and marker.is_file() and json.loads(marker.read_text()) == fingerprint, 'Existing tables require explicit reuse and unchanged test migration fingerprint')
        require(sql('select count(*) from public.journal_entries') == '0', 'Test stack unexpectedly contains journal entries')
        require(sql('select count(*) from journal_private.owner_emails where email !~ ' + literal(synthetic)) == '0',
                'Owner allowlist contains entries outside this synthetic gate')
        for table in ['daily_findings', 'journal_contributions', 'import_batches']:
            require(sql('select count(*) from public.' + table) == '0', 'Unexpected non-gate records in ' + table)

        print('PASS: explicitly reused marked synthetic stack with matching migration fingerprint')
    sql("notify pgrst, 'reload schema'")
    if args.rest_binary:
        # The signing material here is the Auth service's PUBLIC JWKS, never a project signing secret.
        code, jwks = http('/auth/v1/.well-known/jwks.json')
        require(code == 200 and bool(jwks.get('keys')) and all('d' not in key for key in jwks['keys']), 'Local public Auth JWKS unavailable')
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', args.rest_port))  # Fail on a pre-existing listener; never replace one.
        host = '[' + database.hostname + ']' if ':' in database.hostname else database.hostname
        uri = urllib.parse.urlunsplit((database.scheme, 'authenticator:' + urllib.parse.quote(database.password or '', safe='')
            + '@' + host + ':' + str(database.port), database.path, '', ''))
        local_env = dict(os.environ, PGRST_DB_URI=uri, PGRST_DB_SCHEMAS='public', PGRST_DB_ANON_ROLE='anon',
                         PGRST_JWT_SECRET=json.dumps(jwks), PGRST_SERVER_HOST='127.0.0.1',
                         PGRST_SERVER_PORT=str(args.rest_port), PGRST_LOG_LEVEL='warn')
        log = tempfile.NamedTemporaryFile(prefix='journal-owned-postgrest-', suffix='.log', dir='/tmp', delete=False)
        process = subprocess.Popen([str(args.rest_binary)], env=local_env, stdout=log, stderr=log)
        def stop_owned_rest():
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
            log.close()
            print('STOPPED: owned direct PostgREST child')
        atexit.register(stop_owned_rest)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and process.poll() is None:
            try:
                with socket.create_connection(('127.0.0.1', args.rest_port), timeout=0.1):
                    break
            except OSError:
                time.sleep(0.02)
        else:
            raise SystemExit('Owned direct REST did not become ready; inspect its private temporary startup log')
        print('PASS: owned loopback PostgREST started with public Auth JWKS and non-superuser authenticator')

    run = uuid.uuid4().hex[:12]
    users = []
    for kind in ['owner', 'other']:
        email = f'journal-{kind}-{run}@example.invalid'
        code, response = http('/auth/v1/signup', {'email': email, 'password': secrets.token_urlsafe(28)})
        assert code == 200 and response.get('access_token'), f'Local synthetic signup failed ({code})'
        users.append((email, response['user']['id'], response['access_token']))
    owner_email, owner, token = users[0]
    other_token = users[1][2]
    sql('insert into journal_private.owner_emails(email) values (' + literal(owner_email) + ')')

    day_base = (dt.datetime(2000, 2, 1, 12, tzinfo=dt.timezone.utc) - dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)).total_seconds()
    def session(sid=None, started=100, pieces=None, revision=1, state='capturing', played=0):
        started = day_base + started
        sid = sid or str(uuid.uuid4()).upper()
        pieces = pieces if pieces is not None else [dict(id='a', speaker='user', text='Exact synthetic words. ', sequence=0, receivedAt=started+0.125, startMS=0, endMS=10)]
        ordered = sorted(pieces, key=lambda p: (float(p.get('startMS', p['sequence'])), p['sequence']))
        groups = []
        for piece in ordered:
            if groups and groups[-1][-1]['speaker'] == piece['speaker']:
                groups[-1].append(piece)
            else:
                groups.append([piece])
        turns = []
        for group in groups:
            starts, ends = [p['startMS'] for p in group if 'startMS' in p], [p['endMS'] for p in group if 'endMS' in p]
            turn = dict(id=sid + ':' + group[0]['id'], sessionID=sid, speaker=group[0]['speaker'],
                        receivedAt=group[0]['receivedAt'], text=''.join(p['text'] for p in group),
                        sourceEventIDs=[p['id'] for p in group], interrupted=False, interruptionStatus='none_observed',
                        completion='provisional' if state == 'capturing' else 'session_closed',
                        boundary='speaker_change_inferred', heard='unverified', changedAtRevision=revision)
            if starts:
                turn['startMS'] = min(starts)
            if ends:
                turn['endMS'] = max(ends)
            if turns and 'startMS' in turn and 'endMS' in turns[-1] and turn['startMS'] < turns[-1]['endMS']:
                turn['boundary'] = 'overlap_inferred'
            turns.append(turn)
        proofs = {p['id']: json.dumps(p, ensure_ascii=False, sort_keys=True, separators=(',', ':')) for p in pieces}
        return dict(schemaVersion=2, conversationID=sid, dayKey='2000-02-01', timeZone='UTC', startedAt=started,
                    state=state, revision=revision, turns=turns, sourcePieces=proofs,
                    sourceHashes={key: hashlib.sha256(value.encode()).hexdigest() for key, value in proofs.items()},
                    playback=dict(playedFrames=played, queuedFrames=0, stopped=False, interrupted=False))

    def checkpoint(value, expected):
        return 'select public.checkpoint_daily_conversation(' + literal(json.dumps(value)) + '::jsonb,' + str(expected) + ');'

    def transaction(statement):
        claims = json.dumps({'sub': owner, 'role': 'authenticated'})
        return 'begin; set local role authenticated; select set_config(\'request.jwt.claims\',' + literal(claims) + ',true); ' + statement + ' commit;'

    def overlap(first, second, expect_second=True):
        """First transaction holds its acquired RPC/day locks; verify a second real connection waits."""
        suffix = uuid.uuid4().hex[:8]
        a_name, b_name = 'journal_hold_' + suffix, 'journal_wait_' + suffix
        a = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, env=dict(env, PGAPPNAME=a_name))
        a.stdin.write(transaction(first + ' select pg_sleep(1.5);'))
        a.stdin.close()
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            ready = sql('select count(*) from pg_stat_activity where application_name=' + literal(a_name) + " and state='active' and wait_event='PgSleep'")
            if ready == '1':
                break
            time.sleep(0.02)
        else:
            raise AssertionError('First connection never reached its lock-holding barrier')
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as executor:
            future = executor.submit(sql, transaction(second), b_name, False)
            waited = False
            deadline = time.monotonic() + 1
            while time.monotonic() < deadline:
                waiting = sql('select count(*) from pg_stat_activity where application_name=' + literal(b_name) + " and wait_event_type='Lock'")
                if waiting == '1':
                    waited = True
                    break
                time.sleep(0.02)
            assert waited, 'Second real connection did not demonstrate lock contention'
            a.wait(timeout=10)
            assert a.returncode == 0, 'First concurrent writer failed: ' + a.stderr.read()[-800:]
            b = future.result(timeout=10)
        if expect_second:
            assert b.returncode == 0, 'Second concurrent writer failed: ' + b.stderr[-800:]
        else:
            assert b.returncode != 0 and '40001' in b.stderr, 'Competing revision did not reject with 40001'

    # Actual issued Auth JWTs through the local gateway/PostgREST, not mocked claims.
    value = session()
    request = {'session_payload': value, 'expected_revision': 0}
    code, _ = http('/rest/v1/rpc/checkpoint_daily_conversation', request, token, discard=True)
    assert code == 200, f'Authenticated REST checkpoint failed ({code})'
    before = sql('select revision from public.daily_conversations where user_id=' + literal(owner) + '::uuid')
    code, response = http('/rest/v1/rpc/checkpoint_daily_conversation', request, token)
    assert code == 200 and response == {'revision': 1}, 'Lost HTTP receipt replay failed'
    assert sql('select revision from public.daily_conversations where user_id=' + literal(owner) + '::uuid') == before
    code, rows = http('/rest/v1/daily_conversations?select=payload&day_key=eq.' + value['dayKey'], token=token)
    assert code == 200 and len(rows) == 1 and rows[0]['payload']['sessions'] == [value], 'Owner REST readback differs from exact submitted checkpoint'
    print('PASS: positive owner REST read returns exact payload, source proof bytes and hashes')

    code, _ = http('/rest/v1/rpc/checkpoint_daily_conversation', request, other_token)
    assert code == 403, f'Nonowner RPC was not denied ({code})'
    code, _ = http('/rest/v1/rpc/checkpoint_daily_conversation', request)
    assert code in (401, 403), f'Anonymous RPC was not denied ({code})'
    code, rows = http('/rest/v1/daily_conversations?select=record_key', token=other_token)
    assert code == 200 and rows == [], 'Nonowner REST read exposed data'
    code, _ = http('/rest/v1/daily_conversations?select=record_key')
    assert code in (401, 403), 'Anonymous REST read exposed data'
    header, payload, signature = token.split('.')
    forged = '.'.join([header, payload, ('A' if signature[0] != 'A' else 'B') + signature[1:]])
    code, _ = http('/rest/v1/daily_conversations?select=record_key', token=forged)
    assert code == 401, 'Forged Auth signature was not rejected by PostgREST'

    print('PASS: real local Auth JWT RPC/read isolation and lost HTTP receipt exact replay (' + ('direct PostgREST' if rest_api else 'CLI gateway REST') + ')')

    parallel = [session(started=150), session(started=160)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
        receipts = list(executor.map(lambda item: http('/rest/v1/rpc/checkpoint_daily_conversation',
            {'session_payload': item, 'expected_revision': 0}, token), parallel))
    assert all(code == 200 and receipt == {'revision': 1} for code, receipt in receipts), 'Parallel authenticated HTTP checkpoints failed'
    assert sql('select count(*) from public.daily_conversations where user_id=' + literal(owner) + '::uuid') == '1'
    for item in parallel:
        count = sql('select count(*) from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->\'sessions\') s where d.user_id=' + literal(owner) + '::uuid and s->>\'conversationID\'=' + literal(item['conversationID']))
        assert count == '1', 'Parallel HTTP checkpoint duplicated or lost a session'
    print('PASS: two concurrent real JWT HTTP checkpoints yield two receipts and one copy of each session in one daily row')

    later, earlier = session(started=300), session(started=200)
    overlap(checkpoint(later, 0), checkpoint(earlier, 0))
    ids = json.loads(sql('select jsonb_agg(s->>\'conversationID\' order by n) from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->\'sessions\') with ordinality x(s,n) where d.user_id=' + literal(owner) + '::uuid'))
    assert ids.index(earlier['conversationID']) < ids.index(later['conversationID'])
    print('PASS: concurrent independent sessions serialize and earlier offline session inserts chronologically')

    initial = session(started=400)
    sql(transaction(checkpoint(initial, 0)))
    a, b = dict(initial, revision=2, playback=dict(initial['playback'], playedFrames=1)), dict(initial, revision=2, playback=dict(initial['playback'], playedFrames=2))
    overlap(checkpoint(a, 1), checkpoint(b, 1), expect_second=False)
    saved = json.loads(sql('select s from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->\'sessions\') s where d.user_id=' + literal(owner) + '::uuid and s->>\'conversationID\'=' + literal(initial['conversationID'])))
    assert saved == a, 'Rejected competing client changed the committed winner'
    print('PASS: concurrent same-session competing revisions reject stale client with 40001')

    identical = session(started=500)
    overlap(checkpoint(identical, 0), checkpoint(identical, 0))
    count = sql('select count(*) from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->\'sessions\') s where d.user_id=' + literal(owner) + '::uuid and s->>\'conversationID\'=' + literal(identical['conversationID']))
    assert count == '1'
    print('PASS: concurrent identical checkpoint replay remains one session')

    def conversation_payload(value):
        data = dict(id=value['conversationID'], date=day_base, startedAt=value['startedAt'],
                    state='captured' if value['state']=='ended' else 'capturing', closeConfirmed=value['state']=='ended',
                    applied=False, isJournalSession=True, nextSequence=len(value['sourcePieces']), durationSeconds=10)
        if value['state']=='ended': data['endedAt']=value['startedAt']+10
        return data

    def legacy_records(value, two=False):
        sid = value['conversationID']
        pieces = [json.loads(raw) for raw in value['sourcePieces'].values()]
        meta = conversation_payload(value)
        records = [dict(table='conversations', record_key=sid, day_key=value['dayKey'], expected_revision=1 if two else 0, payload=meta)]
        for piece in pieces:
            if two and piece['sequence'] == 0:
                continue
            records.append(dict(table='transcript_fragments', record_key=sid + ':' + piece['id'], conversation_key=sid,
                                expected_revision=0, payload=dict(piece, id=sid+':'+piece['id'], conversationID=sid)))
        return 'select public.sync_journal_records(' + literal(json.dumps(records)) + '::jsonb);'

    for legacy_first in [True, False]:
        initial = session(started=600 if legacy_first else 700)
        sql(transaction(legacy_records(initial)))
        first_piece = json.loads(initial['sourcePieces']['a'])
        second_piece = dict(id='b', speaker='assistant', text='New legacy evidence.', sequence=1, receivedAt=initial['startedAt']+1.125, startMS=20, endMS=30)
        complete = session(sid=initial['conversationID'], started=initial['startedAt']-day_base, pieces=[first_piece, second_piece])
        if legacy_first:
            overlap(legacy_records(complete, two=True), checkpoint(complete, 0))
            expected = complete
        else:
            overlap(checkpoint(initial, 0), legacy_records(complete, two=True))
            expected = initial
        saved = json.loads(sql('select s from public.daily_conversations d cross join lateral jsonb_array_elements(d.payload->\'sessions\') s where d.user_id=' + literal(owner) + '::uuid and s->>\'conversationID\'=' + literal(initial['conversationID'])))
        assert saved == expected, 'Legacy/checkpoint overlap changed protected source payload'
        assert sql('select count(*) from public.transcript_fragments where user_id=' + literal(owner) + '::uuid and conversation_key=' + literal(initial['conversationID'])) == '2'
    print('PASS: both real legacy-refresh/checkpoint lock orders preserve v2 and original fragments')
    print('LIMIT: checkpoint-first later legacy-only evidence remains separate; catch-up is required before cutover')
    print('PASS: native local Auth/REST + genuine separate-connection contention gate; no hosted acceptance claimed')
    if args.serve_sdk:
        def private_json(path, value):
            fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
            with os.fdopen(fd,'w') as out:
                os.fchmod(out.fileno(),0o600);json.dump(value,out)
        # Separate owner: only complete native-shaped records, never unrelated test sessions.
        email='journal-owner-'+uuid.uuid4().hex[:12]+'@example.invalid'
        code, credentials=http('/auth/v1/signup',{'email':email,'password':secrets.token_urlsafe(28)})
        assert code==200 and credentials.get('access_token'),'SDK fixture signup failed'
        sdk_owner=credentials['user']['id'];sdk_token=credentials['access_token']
        sql('insert into journal_private.owner_emails(email) values ('+literal(email)+')')
        item=session(started=800,state='ended');piece=json.loads(item['sourcePieces']['a'])
        second=dict(id='b',speaker='assistant',text='Exact synthetic agent response.',sequence=1,
                    receivedAt=item['startedAt']+1.125,startMS=20,endMS=30)
        item=session(sid=item['conversationID'],started=800,pieces=[piece,second],state='ended')
        records=[dict(table='conversations',record_key=item['conversationID'],day_key=item['dayKey'],
                      expected_revision=0,payload=conversation_payload(item))]
        for fragment in [piece,second]:
            identity=item['conversationID']+':'+fragment['id']
            records.append(dict(table='transcript_fragments',record_key=identity,conversation_key=item['conversationID'],
                expected_revision=0,payload=dict(fragment,id=identity,conversationID=item['conversationID'])))
        code,_=http('/rest/v1/rpc/sync_journal_records',{'records':records},sdk_token)
        assert code==200,'Full native-shaped legacy fixture write failed'
        code,receipt=http('/rest/v1/rpc/checkpoint_daily_conversation',{'session_payload':item,'expected_revision':0},sdk_token)
        assert code==200 and receipt=={'revision':1},'Full native-shaped staged fixture write failed'
        stored=[]
        for table in ['conversations','transcript_fragments','daily_conversations']:
            code,rows=http('/rest/v1/'+table+'?select=record_key,day_key,conversation_key,payload,revision',token=sdk_token)
            assert code==200,'Native fixture owner readback failed'
            stored.extend(dict(table=table,record_key=row['record_key'],day_key=row['day_key'],conversation_key=row['conversation_key'],
                payload=row['payload'],expected_revision=row['revision']) for row in rows)
        assert len(stored)==4 and next(r['payload'] for r in stored if r['table']=='daily_conversations')['sessions']==[item]
        if args.retirement:
            migration = next((ROOT / 'supabase/migrations').glob('*_retire_legacy_voice_storage.sql'))
            sql('begin;'+migration.read_text()+'commit;')
            sql("notify pgrst, 'reload schema'")
            for attempt in range(30):
                code, retired = http('/rest/v1/rpc/retired_voice_session_ids', {}, sdk_token)
                if code == 200: break
                time.sleep(0.1)
            assert code == 200 and item['conversationID'].lower() in retired, 'Retirement RPC did not expose owner tombstone'
            code, forbidden = http('/rest/v1/rpc/retired_voice_session_ids', {}, other_token)
            assert code == 403, 'Nonowner retirement RPC was not denied'
            for table in ['conversations','transcript_fragments','daily_conversations','journal_contributions','import_batches']:
                code,_ = http('/rest/v1/'+table+'?select=record_key',token=sdk_token)
                assert code == 404, 'Retired REST table still exposed: '+table
            print('PASS: committed native retirement, authenticated owner tombstone, nonowner rejection and removed REST tables',flush=True)
        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self,*unused): return None
        forwarding=urllib.request.build_opener(NoRedirect)
        hop={'connection','keep-alive','proxy-authenticate','proxy-authorization','te','trailer','transfer-encoding','upgrade','host','content-length'}
        counts={};counts_lock=threading.Lock();response_gate=ResponseGate()
        class Gateway(BaseHTTPRequestHandler):
            def log_message(self,*unused): pass
            def forward(self):
                if response_gate.handle(self):return
                path=urllib.parse.urlsplit(self.path).path
                if path=='/_journal_test_metrics' and self.command=='GET':
                    with counts_lock: data=json.dumps({'requests':dict(counts)}).encode()
                    self.send_response(200);self.send_header('Content-Type','application/json')
                    self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data);return
                if self.path.startswith('/auth/v1/'): target=api+self.path
                elif self.path.startswith('/rest/v1/'): target=rest_api+self.path.removeprefix('/rest/v1')
                else: self.send_error(404);return
                length=int(self.headers.get('Content-Length','0'))
                if not 0<=length<=8*1024*1024: self.send_error(413);return
                body=self.rfile.read(length) if length else None
                with counts_lock:counts[path]=counts.get(path,0)+1
                request=urllib.request.Request(target,data=body,method=self.command,
                    headers={k:v for k,v in self.headers.items() if k.lower() not in hop})
                try:response=forwarding.open(request,timeout=30)
                except urllib.error.HTTPError as error:response=error
                except (OSError,TimeoutError):self.send_error(502);return
                with response:
                    data=response.read();response_gate.before_forward(self.command,self.path,data);self.send_response(response.status)
                    for k,v in response.headers.items():
                        if k.lower() not in hop:self.send_header(k,v)
                    self.send_header('Content-Length',str(len(data)));self.end_headers()
                    if self.command!='HEAD':self.wfile.write(data)
            do_GET=do_POST=do_PATCH=do_PUT=do_DELETE=do_HEAD=do_OPTIONS=forward
        server=ThreadingHTTPServer(('127.0.0.1',args.sdk_port),Gateway)
        atexit.register(server.server_close);signal.signal(signal.SIGTERM,lambda *_:sys.exit(0))
        restore_path='/tmp/journal-native-sdk-restore-records.json'
        private_json(restore_path,stored)
        fixture=dict(baseURL='http://127.0.0.1:'+str(args.sdk_port),anonKey=config['ANON_KEY'],ownerID=sdk_owner,
            accessToken=sdk_token,refreshToken=credentials['refresh_token'],records=stored,restoreRecordsPath=restore_path,
            outputPath='/tmp/journal-native-sdk-result.json',dayKey=item['dayKey'],sessionID=item['conversationID'],serverPID=os.getpid())
        private_json(args.sdk_fixture_out,fixture)
        print('READY: private SDK fixture written; owned loopback gateway serving until explicit shutdown',flush=True)
        server.serve_forever()



if __name__ == '__main__':
    main()
