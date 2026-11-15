"""Read-only provenance gate; never grants release approval or builds/signs an app."""
import argparse
import json
from pathlib import Path
import re
import subprocess


def git(*args):
    return subprocess.check_output(['git', *args], text=True, stderr=subprocess.DEVNULL).strip()


def validate(sha, tag=''):
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError('An exact lowercase 40-character approved commit SHA is required')
    if git('rev-parse', '--verify', sha + '^{commit}') != sha:
        raise ValueError('Selected object must be a commit')
    main = git('rev-parse', '--verify', 'refs/remotes/origin/main^{commit}')
    if subprocess.run(['git', 'merge-base', '--is-ancestor', sha, main],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        raise ValueError('Candidate is not reachable from fetched origin/main')
    if tag:
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._/-]{0,127}', tag):
            raise ValueError('Invalid release tag name')
        subprocess.run(['git', 'check-ref-format', 'refs/tags/' + tag], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if git('rev-parse', '--verify', 'refs/tags/' + tag + '^{commit}') != sha:
            raise ValueError('Release tag does not resolve to the approved SHA')
    if git('status', '--porcelain', '--untracked-files=all'):
        raise ValueError('Checkout must be clean before preparing a candidate')
    return {'candidate_sha': sha, 'fetched_main_sha': main, 'release_tag': tag or None,
            'approval': 'operator assertion; not independently verified',
            'distribution': 'NOT APPROVED: unsigned Simulator checks only'}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sha', required=True)
    parser.add_argument('--tag', default='')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        report = validate(args.sha, args.tag)
        args.output.write_text(json.dumps(report, indent=2) + '\n')
    except (ValueError, subprocess.CalledProcessError):
        parser.exit(1, 'Candidate provenance rejected; check SHA, tag, main ancestry and clean checkout.\n')
