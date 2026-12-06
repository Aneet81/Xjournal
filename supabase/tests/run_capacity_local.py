#!/usr/bin/env python3
"""Run capacity SQL integration in a fresh loopback-only PostgreSQL cluster.

Requires PostgreSQL 17 binaries and libpq from the same local distribution.
See docs/SERVER_CAPACITY.md for the loopback-only invocation.
"""
import argparse
from datetime import datetime
from ctypes import CDLL, c_char_p, c_int, c_void_p
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import os
import re
import socket
import secrets
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
BOOTSTRAP = """
create role anon;create role authenticated;create role service_role bypassrls;
create schema extensions;create schema auth;
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
create table auth.sessions(id uuid primary key,user_id uuid references auth.users(id),not_after timestamptz);
create function auth.uid() returns uuid language sql stable as $$
 select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$;
create function auth.jwt() returns jsonb language sql stable as $$
 select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;
grant usage on schema auth,public to anon,authenticated,service_role;
"""


def libpq(path):
    library = CDLL(str(path))
    for name, result, arguments in [
        ('PQconnectdb', c_void_p, [c_char_p]), ('PQstatus', c_int, [c_void_p]),
        ('PQexec', c_void_p, [c_void_p, c_char_p]), ('PQresultStatus', c_int, [c_void_p]),
        ('PQgetvalue', c_char_p, [c_void_p, c_int, c_int]), ('PQntuples', c_int, [c_void_p]),
        ('PQerrorMessage', c_char_p, [c_void_p]), ('PQclear', None, [c_void_p]),
        ('PQfinish', None, [c_void_p]),
    ]:
        function = getattr(library, name)
        function.restype = result
        function.argtypes = arguments
    return library


def literal(value):
    if value is None:
        return 'null'
    if isinstance(value, bool):
        return str(value).lower()
    if isinstance(value, int):
        return str(value)
    if isinstance(value, str):
        return "'" + value.replace("'", "''") + "'"
    return literal(json.dumps(value)) + '::jsonb'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bin', type=Path, required=True)
    parser.add_argument('--libpq', type=Path, required=True)
    parser.add_argument('--case', choices=['mix', 'failure', 'all'], default='all')
    args = parser.parse_args()
    library = libpq(args.libpq.resolve())
    env = {'PATH': os.environ['PATH'], 'LC_ALL': 'C'}
    with tempfile.TemporaryDirectory(prefix='st-cap-', dir='/private/tmp') as name:
        root = Path(name)
        data = root / 'db'
        subprocess.run([args.bin/'initdb', '-D', data, '-U', 'postgres', '-A', 'trust',
                        '--no-locale', '--encoding=UTF8'], env=env, check=True, capture_output=True, timeout=30)
        with socket.socket() as reservation:
            reservation.bind(('127.0.0.1',0))
            port = reservation.getsockname()[1]
        with (root/'postgres.log').open('w') as log:
            server = subprocess.Popen([args.bin/'postgres', '-D', data, '-h', '127.0.0.1', '-p', str(port), '-k', '',
                                       '-c', 'max_connections=24', '-c', 'shared_buffers=32MB',
                                       '-c', 'statement_timeout=3000', '-c', 'log_connections=off'],
                                      env=env, stdout=log, stderr=log)
            try:
                exercise(root, library, env, port, server, args.case)
            finally:
                server.terminate()
                try:
                    server.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=5)


def exercise(root, library, env, port, server, selected):
    def sql(query):
        conn = library.PQconnectdb(f'hostaddr=127.0.0.1 port={port} dbname=postgres user=postgres connect_timeout=2'.encode())
        try:
            if library.PQstatus(conn):
                raise ConnectionError('Local PostgreSQL is unavailable')
            result = library.PQexec(conn, query.encode())
            try:
                if library.PQresultStatus(result) not in (1, 2):
                    raise RuntimeError(library.PQerrorMessage(conn).decode().strip())
                if library.PQntuples(result):
                    return library.PQgetvalue(result, 0, 0).decode()
            finally:
                library.PQclear(result)
        finally:
            library.PQfinish(conn)

    for _ in range(80):
        if server.poll() is not None:
            break
        if 'database system is ready to accept connections' in (root/'postgres.log').read_text():
            break
        time.sleep(.05)
    else:
        raise RuntimeError('Owned database did not become ready')
    if server.poll() is not None:
        raise RuntimeError((root/'postgres.log').read_text())
    sql(BOOTSTRAP)
    for path in sorted((ROOT/'supabase/migrations').glob('*.sql')):
        if not path.name.endswith('_journal_embedding_pipeline.sql'):
            try:
                sql(path.read_text())
            except RuntimeError as error:
                raise RuntimeError(f'{path.name}: {error}') from error
    sql("update journal_private.service_control set allow_new=true;"
        "select public.touch_journal_service(md5('capacity-watchdog')::uuid,'watchdog','sql-watchdog');")
    allowed = {'touch_journal_service','begin_journal_call','update_journal_call','journal_call_state',
               'pulse_journal_call','record_journal_call_terminal','read_live_journal_day','journal_service_readiness',
               'enqueue_journal_work','read_journal_work','claim_journal_work','dispatch_journal_work',
               'finish_journal_work','journal_work_current','claim_orphan_journal_call'}
    timings = []
    token = secrets.token_hex(24)
    running = peak = 0
    waits = []
    queue_ms = []
    lock = threading.Lock()

    class Bridge(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            nonlocal running, peak
            if self.headers.get('Authorization') != token:
                self.send_error(403)
                return
            try:
                path = self.path.removeprefix('/')
                body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                queued = time.monotonic()
                with pool_limit:
                    with lock:
                        waits.append((time.monotonic() - queued) * 1000)
                        running += 1
                        peak = max(peak, running)
                    try:
                        output = dispatch(path, body)
                    finally:
                        with lock:
                            running -= 1
                status, content = 200, output.encode()
            except (ValueError, RuntimeError) as error:
                status, content = 409, json.dumps({'error':str(error)}).encode()
            self.send_response(status)
            self.send_header('Content-Type','application/json')
            self.send_header('Content-Length',str(len(content)))
            self.end_headers()
            self.wfile.write(content)

    def dispatch(path, body):
        started = time.monotonic()
        if path == 'seed':
            seed(sql, body)
            output = 'null'
        elif path == 'expire_primary':
            sql("update journal_private.call_controls set heartbeat=now()-interval '46 seconds' where state='open'")
            output = 'null'
        elif path == 'state':
            output = sql("""select json_build_object(
             'unfinishedCalls',(select count(*) from journal_private.call_controls where not final),
             'holds',(select count(*) from journal_private.talk_voice_reservations where used_seconds is null),
             'jobs',(select count(*) from journal_private.service_work where state='complete'),
             'checkpoints',(select count(*) from public.session_conversations),
             'checkpointFingerprint',(select md5(string_agg(payload::text,'' order by user_id,record_key))
                                      from public.session_conversations),
             'maxQueueMs',(select round(max(extract(epoch from (updated_at-created_at))*1000))
                           from journal_private.service_work where state='complete'))""")
        else:
            if path not in allowed or not all(re.fullmatch('p_[a-z_]+', key) for key in body):
                raise ValueError('Unexpected local RPC')
            arguments = ','.join(f'{key}=>{literal(value)}' for key,value in body.items())
            output = sql("set role service_role; select coalesce(to_jsonb(public."
                         f"{path}({arguments}))::text,'null')")
        with lock:
            if path=='claim_journal_work':
                claimed=json.loads(output)
                if claimed:
                    queue_ms.append((datetime.fromisoformat(claimed['updated_at']) -
                                     datetime.fromisoformat(claimed['created_at'])).total_seconds()*1000)
            timings.append((path, (time.monotonic()-started)*1000))
        return output

    pool_limit = threading.BoundedSemaphore(8)
    with ThreadingHTTPServer(('127.0.0.1',0), Bridge) as bridge:
        bridge.request_queue_size = 64
        thread = threading.Thread(target=bridge.serve_forever, daemon=True)
        thread.start()
        try:
            selection = [] if selected == 'all' else ['--test-name-pattern', selected]
            subprocess.run(['node','--test',*selection,'server/live-gateway/capacity-sql.integration.test.mjs'],
                           cwd=ROOT, env={**env,'JOURNAL_CAPACITY_SQL_PORT':str(bridge.server_port),
                                              'JOURNAL_CAPACITY_SQL_TOKEN':token},
                           check=True, timeout=110)
        finally:
            bridge.shutdown()
            thread.join()
            print(f'Queue to claim, ms: {sorted(round(ms) for ms in queue_ms)}')
            print(f'Peak active SQL bridge requests {peak}/8, max bridge wait {max(waits, default=0):.1f} ms')
            for operation in sorted({operation for operation, _ in timings}):
                values = sorted(ms for name,ms in timings if name == operation)
                print(f'{operation}: n={len(values)} p95={values[int((len(values)-1)*.95)]:.1f} ms')


def seed(sql, accounts):
    for account in accounts:
        owner, session, consent, source = (literal(account[key]) for key in ('owner','sessionID','consentID','source'))
        sql(f"""insert into auth.users values({owner},gen_random_uuid()||'@example.invalid',now());
         insert into auth.sessions values({session},{owner},null);
         insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,
          first_day,ai_consent_version,ai_consent_at,ai_consent_id)
         values({owner},true,1439,'UTC',1200,current_date,1,now(),{consent});
         insert into public.journal_entries(user_id,record_key,day_key,payload)
         values({owner},'2000-02-29','2000-02-29',
          jsonb_build_object('dayKey','2000-02-29','journal',{literal(account['marker'])}));
         set role authenticated;
         select set_config('request.jwt.claims',json_build_object('sub',{owner},'role','authenticated')::text,false);
         select public.checkpoint_session_conversation(jsonb_build_object(
          'schemaVersion',4,'conversationID',{source},'revision',1,'dayKey','2000-02-29',
          'startedAt',100,'endedAt',110,'state','ended','transcript','User: Synthetic capacity source'),0);""")


if __name__ == '__main__':
    main()
