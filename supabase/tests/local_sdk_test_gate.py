"""Synthetic loopback gateway hook only. Never imported by the application."""
import datetime
import json
import threading
import time
import urllib.parse


class ResponseGate:
    """Hold one fully read backend GET response, without retaining its bytes in gate state."""
    def __init__(self):
        self._lock = threading.Lock()
        self._event = threading.Event()
        self._timer = None
        self._generation = 0
        self._armed = False
        self._waiting = False
        self._revision = None
        self._timed_out = False
        self._day = None
        self._deadline = 0

    def status(self):
        with self._lock:
            return dict(waiting=self._waiting, observedSessionRevision=self._revision, timedOut=self._timed_out)

    def arm(self, day, timeout=15):
        if not isinstance(day, str) or len(day) != 10 or datetime.date.fromisoformat(day).isoformat() != day:
            raise ValueError('Synthetic civil day required')
        if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) or not 0 < timeout <= 15:
            raise ValueError('Deadline must be positive and at most fifteen seconds')
        with self._lock:
            if self._armed or self._waiting:
                raise RuntimeError('Gate already armed')
            if self._timer:
                self._timer.cancel()
            self._generation += 1
            generation = self._generation
            self._event = threading.Event()
            self._day, self._armed, self._waiting = day, True, False
            self._revision, self._timed_out = None, False
            self._deadline = time.monotonic() + timeout
            self._timer = threading.Timer(timeout, self._expire, args=(generation,))
            self._timer.daemon = True
            self._timer.start()
        return self.status()

    def _expire(self, generation):
        with self._lock:
            if generation == self._generation and (self._armed or self._waiting):
                self._armed, self._waiting, self._timed_out = False, False, True
                self._event.set()

    def release(self):
        with self._lock:
            self._armed, self._waiting = False, False
            self._event.set()
            if self._timer:
                self._timer.cancel()
        return self.status()

    def before_forward(self, method, path, data):
        url = urllib.parse.urlsplit(path)
        if method != 'GET' or url.path != '/rest/v1/daily_conversations':
            return
        query = urllib.parse.parse_qs(url.query)
        if not any('payload' in select.split(',') or select == '*' for select in query.get('select', [])):
            return
        with self._lock:
            if not self._armed or not any('eq.' + self._day in query.get(key, []) for key in ['record_key', 'day_key']):
                return
            generation, event = self._generation, self._event
            self._armed, self._waiting = False, True
            # The actual HTTP handler has read the backend response completely before calling us.
            try:
                rows = json.loads(data)
                values = [session['revision'] for row in rows if row.get('payload', {}).get('dayKey') == self._day
                          for session in row.get('payload', {}).get('sessions', [])
                          if type(session.get('revision')) is int]
                self._revision = max(values) if values else None
            except (TypeError, ValueError, KeyError, AttributeError):
                self._revision = None
            remaining = max(0, self._deadline - time.monotonic())
        # Do not hold the state lock: repair POSTs, status and release must remain independent.
        if not event.wait(remaining):
            self._expire(generation)

    def handle(self, handler):
        path = urllib.parse.urlsplit(handler.path).path
        if not path.startswith('/_journal_test_gate/'):
            return False
        code = 200
        try:
            if path == '/_journal_test_gate/status' and handler.command == 'GET':
                result = self.status()
            elif path == '/_journal_test_gate/release' and handler.command == 'POST':
                result = self.release()
            elif path == '/_journal_test_gate/arm' and handler.command == 'POST':
                length = int(handler.headers.get('Content-Length', '0'))
                if not 0 < length <= 4096:
                    raise ValueError('Invalid local gate request size')
                body = json.loads(handler.rfile.read(length))
                result = self.arm(body['dayKey'], body.get('timeoutSeconds', 15))
            else:
                code, result = 404, self.status()
        except RuntimeError:
            code, result = 409, self.status()
        except (TypeError, ValueError, KeyError):
            code, result = 400, self.status()
        data = json.dumps(result).encode()
        handler.send_response(code)
        handler.send_header('Content-Type', 'application/json')
        handler.send_header('Content-Length', str(len(data)))
        handler.end_headers()
        handler.wfile.write(data)
        return True
