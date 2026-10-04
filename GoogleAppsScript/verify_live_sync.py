"""Replay an unchanged, owner-approved day snapshot; never print its text/token.

Provide two ignored private JSON files: {url, token} and a complete existing
day snapshot. Read the Sheet before/after separately to verify unchanged cells
and exactly one row for the date. This writes receipt records in Sync Log.
Snapshot time fields must use the app's clock text (or the original displayed
Sheet time), never a native numeric time fraction such as 0.8125.
"""
import json
import subprocess
import sys
import uuid
from pathlib import Path

setup = json.loads(Path(sys.argv[1]).read_text())
snapshot = json.loads(Path(sys.argv[2]).read_text())

def send(payload):
    result = subprocess.run(
        ['curl', '--fail', '--silent', '--show-error', '--location', '--max-time', '30',
         '-H', 'Content-Type: application/json', '--data-binary', '@-', setup['url']],
        input=json.dumps(payload), capture_output=True, text=True, check=True)
    return json.loads(result.stdout)

rows = []
for _ in range(5):
    payload = {**snapshot, 'token': setup['token'], 'submission_id': snapshot['date'] + '-verify-' + uuid.uuid4().hex}
    receipt = send(payload)
    assert receipt.get('ok') is True and receipt.get('date') == snapshot['date'], 'Date not acknowledged'
    assert isinstance(receipt.get('row'), int), 'Missing row receipt'
    rows.append(receipt['row'])
assert len(set(rows)) == 1, 'Repeated submissions did not update the same row'
retry = send(payload)
assert retry.get('ok') is True and retry.get('date') == snapshot['date'] and retry.get('row') == rows[-1] and retry.get('duplicate') is True, 'Retry not idempotent'
invalid = send({**payload, 'submission_id': 'invalid-date-' + uuid.uuid4().hex, 'date': '2026-02-30'})
assert invalid.get('ok') is False, 'Invalid date was accepted'
unauthorized = send({**payload, 'token': 'invalid-test-token'})
assert unauthorized.get('ok') is False, 'Wrong token was accepted'
print(json.dumps({'date': snapshot['date'], 'successfulSubmissions': len(rows), 'sameRow': rows[0], 'retryAcknowledged': True, 'invalidDateRejected': True, 'wrongTokenRejected': True}))
