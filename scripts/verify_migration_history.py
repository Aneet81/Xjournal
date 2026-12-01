#!/usr/bin/env python3
"""Read-only comparison with a privately exported Supabase migration ledger.

Export using: select to_jsonb(m) as migration from
supabase_migrations.schema_migrations m order by version
Never prints recorded SQL, credentials or customer records; never changes a database.
"""
import argparse
import hashlib
import json
from pathlib import Path


def verify(root, history):
    entries = json.loads((root / 'supabase/migration-history.json').read_text())['entries']
    expected = {e['version']: e for e in entries}
    if len(expected) != len(entries):
        raise ValueError('Duplicate manifest version')
    records = [r['migration'] for r in history['rows']]
    actual = {r['version']: r for r in records}
    if len(actual) != len(records):
        raise ValueError('Duplicate recorded version')
    files = {p.relative_to(root).as_posix() for p in (root / 'supabase/migrations').glob('*.sql')}
    errors = []
    if files != {e['file'] for e in entries}:
        errors.append('Migration files differ from the reviewed manifest')
    if set(actual) != set(expected):
        errors.append('Local and hosted version sets differ')
    for version, entry in expected.items():
        path = root / entry['file']
        if path.parent != root / 'supabase/migrations' or not path.name.startswith(version + '_'):
            errors.append('Invalid manifest path: ' + version)
            continue
        if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != entry['file_sha256']:
            errors.append('Reviewed local SQL changed: ' + version)
        if entry.get('operator_file'):
            operator = root / entry['operator_file']
            if not operator.is_file() or hashlib.sha256(operator.read_bytes()).hexdigest() != entry['operator_sha256']:
                errors.append('Reviewed operator SQL changed: ' + version)
        record = actual.get(version)
        if record is None:
            continue
        if record.get('name') != entry['name']:
            errors.append('Recorded name changed: ' + version)
        payload = ''.join(record.get('statements') or [])
        if hashlib.sha256(payload.encode()).hexdigest() != entry['recorded_sql_sha256']:
            errors.append('Reviewed hosted SQL changed: ' + version)
    return {'matched': not errors, 'localCount': len(files), 'hostedCount': len(actual), 'errors': errors}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--history-json', type=Path, required=True)
    args = parser.parse_args()
    result = verify(Path(__file__).resolve().parents[1], json.loads(args.history_json.read_text()))
    print(json.dumps(result))
    raise SystemExit(0 if result['matched'] else 1)
