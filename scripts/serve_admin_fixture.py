#!/usr/bin/env python3
"""Serve the real operator UI/SDK against disposable synthetic Auth/RPC responses on loopback."""
import argparse
import base64
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit, parse_qs

ROOT = Path(__file__).resolve().parents[1] / 'admin'
OWNER = '11111111-1111-4111-8111-111111111111'
MEMBER = '22222222-2222-4222-8222-222222222222'
requests = []
state = {'operator': True, 'fail': False, 'allowed': True}
def token():
    import time
    def encode(v): return base64.urlsafe_b64encode(json.dumps(v).encode()).decode().rstrip('=')
    return encode({'alg':'none'})+'.'+encode({'sub':OWNER,'exp':int(time.time())+3600,'role':'authenticated','session_id':'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'})+'.synthetic'
def user(): return {'id':OWNER,'aud':'authenticated','role':'authenticated','email':'operator@example.invalid','app_metadata':{},'user_metadata':{},'created_at':'2026-01-01T00:00:00Z'}
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def reply(self,obj,status=200):
        raw=json.dumps(obj).encode();self.send_response(status);self.send_header('Content-Type','application/json');self.send_header('Cache-Control','no-store');self.end_headers()
        try: self.wfile.write(raw)
        except BrokenPipeError: pass
    def do_POST(self):
        value=json.loads(self.rfile.read(int(self.headers.get('Content-Length',0))) or '{}');path=urlsplit(self.path).path
        if path=='/__control': state.update(value);return self.reply(state)
        if path.endswith('/otp'):
            assert value.get('create_user') is False
            requests.append({'operation':'otp'});return self.reply({})
        if path.endswith('/logout'): return self.reply({})
        if path.startswith('/rest/v1/rpc/'):
            assert self.headers.get('Authorization','').endswith('.synthetic')
            name=path.rsplit('/',1)[-1];requests.append({'operation':name,'parameters':value})
            if not state['operator']: return self.reply({'code':'42501','message':'Operator access required'},403)
            if state['fail']: return self.reply({'code':'unavailable','message':'Synthetic outage'},503)
            if name=='app_operator_overview': return self.reply({'checked_at':'2026-11-26T17:00:00Z','accounts':2,'approved_accounts':int(state['allowed']),'journal_days':40,'saved_talks':12,'jobs_needing_attention':1,'latest_save_at':'2026-11-26T16:58:00Z','billing':None,'live_devices':None})
            if name=='app_operator_accounts': return self.reply([{'id':MEMBER,'email':'tester@example.invalid','confirmed':True,'allowed':state['allowed'],'created_at':'2026-11-20T12:00:00Z'}])
            if name=='app_operator_set_access':
                import time
                time.sleep(state.get('mutation_delay',0))
                assert value.get('p_user_id')==MEMBER
                if state['allowed']!=value['p_expected'] and state['allowed']!=value['p_allowed']: return self.reply({'code':'40001','message':'Refresh'},409)
                state['allowed']=value['p_allowed'];return self.reply({'id':MEMBER,'allowed':state['allowed']})
        return self.reply({'error':'unexpected_mutation'},400)
    def do_GET(self):
        path=urlsplit(self.path).path
        if path=='/favicon.ico':
            self.send_response(204);self.end_headers();return
        if path=='/__report':return self.reply(requests)
        if path=='/__magic.html':
            raw=('<a href="/#access_token='+token()+'&refresh_token=synthetic-refresh&expires_in=3600&token_type=bearer&type=magiclink">Open synthetic sign-in link</a>').encode();kind='text/html'
        elif path=='/config.js':
            raw=f'export const config={{url:"http://127.0.0.1:{self.server.server_port}",key:"sb_publishable_synthetic",redirectUrl:"http://127.0.0.1:{self.server.server_port}/"}};'.encode();kind='text/javascript'
        elif path=='/auth/v1/user': return self.reply(user())
        elif path.startswith('/rest/v1/'): return self.reply({'error':'direct_table_read_forbidden'},403)
        else:
            target=ROOT/(path.lstrip('/') or 'index.html')
            if not target.resolve().is_relative_to(ROOT.resolve()) or not target.is_file():return self.reply({},404)
            raw=target.read_bytes();kind={'.html':'text/html','.js':'text/javascript','.css':'text/css'}.get(target.suffix,'text/plain')
        self.send_response(200);self.send_header('Content-Type',kind);self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(raw)
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--port',type=int,default=8765);args=parser.parse_args()
    print(f'Synthetic operator fixture: http://127.0.0.1:{args.port}',flush=True)
    ThreadingHTTPServer(('127.0.0.1',args.port),Handler).serve_forever()
