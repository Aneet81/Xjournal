import json
import threading
import time
import unittest
from local_sdk_test_gate import ResponseGate


class ResponseGateTests(unittest.TestCase):
    def setUp(self):
        self.gate = ResponseGate()
        self.addCleanup(self.gate.release)
        self.path = '/rest/v1/daily_conversations?select=record_key,payload,revision&record_key=eq.2000-01-01'
        self.body = json.dumps([{'payload': {'dayKey': '2000-01-01', 'sessions': [{'revision': 5}]}}]).encode()

    def wait_until(self, condition):
        deadline = time.monotonic() + 1
        while time.monotonic() < deadline:
            if condition(): return
            time.sleep(.005)
        self.fail('Gate did not reach its expected state')

    def test_only_one_actual_payload_response_waits_and_release_keeps_observed_revision(self):
        self.gate.arm('2000-01-01')
        done = threading.Event()
        worker = threading.Thread(target=lambda: (self.gate.before_forward('GET', self.path, self.body), done.set()))
        worker.start(); self.addCleanup(worker.join, 1)
        self.wait_until(lambda: self.gate.status()['waiting'])
        self.assertEqual(self.gate.status(), dict(waiting=True, observedSessionRevision=5, timedOut=False))
        self.assertFalse(done.is_set())
        # A second matching payload response and a repair POST never wait.
        self.gate.before_forward('GET', self.path, self.body)
        self.gate.before_forward('POST', '/rest/v1/rpc/reconcile_daily_conversation_sources', b'{}')
        self.gate.release(); self.assertTrue(done.wait(1))
        self.assertEqual(self.gate.status(), dict(waiting=False, observedSessionRevision=5, timedOut=False))

    def test_head_wrong_day_and_post_do_not_consume_arm(self):
        self.gate.arm('2000-01-01')
        for method, path in [('GET', self.path.replace('record_key,payload,revision', 'record_key,revision')),
                             ('GET', self.path.replace('eq.2000-01-01', 'eq.2000-01-02')),
                             ('HEAD', self.path), ('POST', self.path)]:
            self.gate.before_forward(method, path, self.body)
        self.assertIsNone(self.gate.status()['observedSessionRevision'])
        worker = threading.Thread(target=lambda: self.gate.before_forward('GET', self.path, self.body))
        worker.start(); self.wait_until(lambda: self.gate.status()['waiting']); self.gate.release(); worker.join(1)
        self.assertFalse(worker.is_alive())

    def test_deadline_releases_and_explicitly_signals_test_failure(self):
        self.gate.arm('2000-01-01', .03)
        worker = threading.Thread(target=lambda: self.gate.before_forward('GET', self.path, self.body))
        worker.start(); worker.join(1)
        self.assertFalse(worker.is_alive())
        self.assertEqual(self.gate.status(), dict(waiting=False, observedSessionRevision=5, timedOut=True))
        self.assertTrue(self.gate.release()['timedOut'])
        self.gate.arm('2000-01-01'); self.assertFalse(self.gate.status()['timedOut'])

    def test_invalid_day_deadline_and_double_arm_fail(self):
        for day, timeout in [('2000-02-30', 15), ('2000-01-01', 16), ('2000-01-01', True)]:
            with self.assertRaises(ValueError): self.gate.arm(day, timeout)
        self.gate.arm('2000-01-01')
        with self.assertRaises(RuntimeError): self.gate.arm('2000-01-01')


if __name__ == '__main__': unittest.main()
