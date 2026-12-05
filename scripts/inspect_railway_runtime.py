#!/usr/bin/env python3
"""Read exactly two fixed runtime files in each existing production container.

Uses an already authenticated official Railway CLI; never links a workspace,
changes configuration, deploys, creates a session, or reads environment values.
"""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess

PROJECT = '7fd2f655-f144-443d-aa70-26a8e6ee384f'
ENVIRONMENT = '1af6f522-2737-4d4c-9899-f118af73bdd3'
SERVICES = {'primary': 'f0992745-1057-4c11-ac4d-662500435fdd',
            'watchdog': '0f21e93a-be0b-40d0-bade-a7f637acfc06'}
FILES = ['/app/server/live-gateway/call-supervisor.mjs',
         '/app/server/live-gateway/service-sideband.mjs']
EXPECTED = {
    'baseline': ['203970afb74738bae024e02d0cbb07561b337315552a86edbbc269f65328f57b',
                 '985c9433e0813bd0a738443446777462bc8308b933b936a44d9019fe8c638cd8'],
    'fixed': ['a4dd7472e3020473ac16e839b175d6c0ef2a449ac008d5b9ae1bb56882ea2604',
              '94796ee1219d0b8c0013ed5dc2f5c5562d32b3999e604cfdf7efaac60698f941']}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--expect', choices=EXPECTED, required=True)
    parser.add_argument('--cli', type=Path, default=Path.home() / '.local/share/xjournal-railway-cli/node_modules/.bin/railway')
    parser.add_argument('--identity', type=Path, required=True, help='Existing Railway-registered private key; contents are never read by this script')
    args = parser.parse_args()
    checked_at = datetime.now(timezone.utc).isoformat()
    reports = []
    for name, service in SERVICES.items():
        command = [str(args.cli), 'ssh', '--project', PROJECT, '--environment', ENVIRONMENT,
                   '--service', service, '--identity-file', str(args.identity), '--', 'sha256sum', *FILES]
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=60, check=False)
        except (OSError, subprocess.TimeoutExpired):
            raise SystemExit(f'{name}: inspection unavailable; check local CLI authentication/connectivity')
        # Do not print arbitrary CLI error/authentication output into technical logs.
        if result.returncode:
            raise SystemExit(f'{name}: read-only inspection failed (exit {result.returncode}); use the official CLI to resolve access')
        actual = {}
        for line in result.stdout.splitlines():
            match = re.fullmatch(r'([0-9a-f]{64})\s+(/app/server/live-gateway/[a-z-]+\.mjs)', line.strip())
            if match:
                if match[2] in actual:
                    raise SystemExit(f'{name}: duplicate runtime hash')
                actual[match[2]] = match[1]
        if set(actual) != set(FILES):
            raise SystemExit(f'{name}: expected exactly the two fixed runtime file hashes')
        reports.append({'service': name, 'serviceID': service, 'hashes': actual,
                        'matches': all(actual[file] == expected for file, expected in zip(FILES, EXPECTED[args.expect]))})
    print(json.dumps({'checkedAtUTC': checked_at, 'expectation': args.expect, 'services': reports}, indent=2))
    return 0 if all(row['matches'] for row in reports) else 1

if __name__ == '__main__':
    raise SystemExit(main())
