#!/usr/bin/env python3
"""Synthetic local Auth/PostgREST fixture for the actual vendored browser SDK.
No connection to production. Run with --port 8765, then open localhost:8765.
Write {"fail":true}, {"owner":false}, or {"delay":3} to /tmp/journal-admin-fixture-control.json.
Request assertions are exposed at /__report; only synthetic data is used.
"""
import argparse, base64, json, time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import urlsplit, parse_qs
ROOT = Path(__file__).resolve().parents[1] / 'admin'
CONTROL = Path('/tmp/journal-admin-fixture-control.json')
OWNER = '00000000-0000-4000-8000-000000000001'
requests = []

def controls():
    try: return json.loads(CONTROL.read_text())
    except (FileNotFoundError, json.JSONDecodeError): return {}

def token():
    enc = lambda obj: base64.urlsafe_b64encode(json.dumps(obj).encode()).decode().rstrip('=')
    return enc({'alg': 'HS256', 'typ': 'JWT'}) + '.' + enc({'sub': OWNER, 'exp': int(time.time()) + 3600, 'role': 'authenticated'}) + '.synthetic'

def user(): return {'id': OWNER, 'aud': 'authenticated', 'role': 'authenticated', 'email': 'owner@example.test', 'app_metadata': {}, 'user_metadata': {}, 'created_at': '2026-01-01T00:00:00Z'}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def reply(self, obj, status=200, headers=None):
        body = json.dumps(obj).encode()
        self.send_response(status); self.send_header('Content-Type', 'application/json')
        self.send_header('Cache-Control', 'no-store')
        for key, val in (headers or {}).items(): self.send_header(key, val)
        self.end_headers()
        if self.command != 'HEAD':
            try: self.wfile.write(body)
            except BrokenPipeError: pass
    def do_HEAD(self): self.do_GET()
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))) or '{}')
        path = urlsplit(self.path).path
        if path.endswith('/otp'):
            assert parse_qs(urlsplit(self.path).query).get('redirect_to') == [f'http://127.0.0.1:{self.server.server_port}/'], self.path
            assert body.get('create_user') is False, body
            requests.append({'operation': 'otp', 'create_user': body.get('create_user')}); return self.reply({})
        if path.endswith('/verify'):
            return self.reply({'access_token': token(), 'token_type': 'bearer', 'expires_in': 3600, 'refresh_token': 'synthetic-refresh', 'user': user()})
        if path.endswith('/logout'): return self.reply({})
        if path.endswith('/rpc/is_legacy_dashboard_user'):
            requests.append({'operation': 'owner_gate'}); return self.reply(controls().get('owner', True))
        return self.reply({'error': 'unexpected_mutation'}, 400)
    def do_GET(self):
        url = urlsplit(self.path); path = url.path
        if path == '/__magic.html':
            self.send_response(200); self.send_header('Content-Type','text/html'); self.end_headers(); self.wfile.write(('<a href="/#access_token='+token()+'&refresh_token=synthetic-refresh&expires_in=3600&token_type=bearer&type=magiclink">Open synthetic sign-in link</a>').encode()); return
        if path == '/__tests.html':
            self.send_response(200); self.send_header('Content-Type','text/html'); self.end_headers(); self.wfile.write((ROOT.parent/'scripts/admin_contract_tests.html').read_bytes()); return
        if path == '/__report': return self.reply(requests)
        if path == '/config.js':
            self.send_response(200); self.send_header('Content-Type','text/javascript'); self.end_headers()
            self.wfile.write(f'export const config = {{url:"http://127.0.0.1:{self.server.server_port}",key:"sb_publishable_synthetic",redirectUrl:"http://127.0.0.1:{self.server.server_port}/"}};'.encode()); return
        if path == '/auth/v1/user':
            if not self.headers.get('Authorization', '').endswith('.synthetic'): return self.reply({'msg': 'not signed in'}, 401)
            return self.reply(user())
        if path.startswith('/rest/v1/'):
            query = parse_qs(url.query)
            assert self.headers.get('Authorization', '').endswith('.synthetic')
            assert query.get('user_id') == ['eq.' + OWNER], query
            selection = query.get('select', [''])[0]
            assert '*' not in selection and 'transcript' not in selection
            assert selection != 'payload'
            requests.append({'operation':'read', 'table':path.split('/')[-1], 'select':selection, 'method':self.command, 'owner_filter':True})
            cfg = controls(); time.sleep(cfg.get('delay', 0))
            if cfg.get('fail'): return self.reply({'message': 'synthetic failure'}, 503)
            table = path.split('/')[-1]
            if self.command == 'HEAD': return self.reply(None, headers={'Content-Range':'*/' + str({'session_conversations':12, 'journal_entries':40, 'daily_findings':9, 'hwmt_backend_jobs':1}[table])})
            if table == 'session_conversations':
                assert selection == 'day_key,revision,updated_at,state:payload->>state'
                return self.reply([{'day_key':'2026-11-09', 'state':'ended', 'revision':42, 'updated_at':'2026-11-09T18:05:00Z'}, {'day_key':'2026-11-08', 'state':'interrupted', 'revision':23, 'updated_at':'2026-11-08T16:00:00Z'}])
            if table == 'hwmt_backend_jobs': return self.reply([{'day_key':'2026-11-09','state':'held','attempts':3,'created_at':'2026-11-09T18:06:00Z','completed_at':None}])
            if table == 'hwmt_backend_settings': return self.reply({'enabled':True,'managed':True,'minute_of_day':1320,'time_zone':'America/New_York','word_threshold':1200})
            return self.reply([], 404)
        target = ROOT / (path.lstrip('/') or 'index.html')
        if not target.resolve().is_relative_to(ROOT.resolve()) or not target.is_file(): return self.reply({}, 404)
        kind = {'.html':'text/html','.js':'text/javascript','.css':'text/css'}.get(target.suffix,'text/plain')
        self.send_response(200); self.send_header('Content-Type',kind); self.send_header('Cache-Control','no-store'); self.end_headers(); self.wfile.write(target.read_bytes())

if __name__ == '__main__':
    parser = argparse.ArgumentParser(); parser.add_argument('--port',type=int,default=8765); args=parser.parse_args()
    print(f'Synthetic dashboard fixture: http://127.0.0.1:{args.port}', flush=True)
    ThreadingHTTPServer(('127.0.0.1',args.port), Handler).serve_forever()
