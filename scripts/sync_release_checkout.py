"""Refresh a dedicated source checkout; never build, install or approve a release."""
import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

REMOTE = 'git@github.com:Aneet81/Xjournal.git'
BUILD_APPS = {'Xcode', 'xcodebuild', 'XCBBuildService', 'SWBBuildService', 'XCBuildService'}


class Blocked(Exception):
    def __init__(self, reason, message):
        self.reason, self.message = reason, message


def atomic_json(path, value):
    descriptor, name = tempfile.mkstemp(dir=path.parent, prefix='.sync-', suffix='.tmp')
    try:
        with os.fdopen(descriptor, 'w') as stream:
            json.dump(value, stream, indent=2)
            stream.write('\n')
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


def build_active():
    try:
        result = subprocess.run(['/bin/ps', '-axo', 'comm='], check=True,
                                capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        raise Blocked('process_check_failed', 'Cannot establish whether Xcode/builds are idle.')
    return any(Path(line.strip()).name in BUILD_APPS for line in result.stdout.splitlines())


def git(checkout, *args, timeout=15):
    environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    # The dedicated clone retains the Mac's verified SSH identity/known-hosts configuration.
    # Setup adds noninteractive SSH options without weakening host verification.
    environment.update(GIT_TERMINAL_PROMPT='0', GIT_LFS_SKIP_SMUDGE='1')
    try:
        return subprocess.run(['/usr/bin/git', '-c', 'core.hooksPath=/dev/null',
                               '-c', 'core.fsmonitor=false', '-c', 'submodule.recurse=false',
                               '-C', str(checkout), *args], check=True, capture_output=True,
                              text=True, timeout=timeout, env=environment).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        raise Blocked('git_failed', 'Git operation failed; no reset, stash or cleanup was attempted.')


@contextmanager
def release_lock(control):
    descriptor = os.open(control / 'sync.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Blocked('locked', 'A sync or launcher-owned Xcode session holds the release lock.')
        yield
    finally:
        os.close(descriptor)


def check_idle(root, checkout, check_process):
    if (root / '.sync/PAUSE_SYNC').exists():
        raise Blocked('paused', 'Source sync is paused; the pinned checkout is preserved.')
    if check_process():
        raise Blocked('build_active', 'Xcode or a build service is active; source is unchanged.')
    if git(checkout, 'status', '--porcelain=v1', '--untracked-files=all'):
        raise Blocked('dirty', 'Release checkout has changes; preserve and review them before syncing.')
    if git(checkout, 'rev-parse', '--abbrev-ref', 'HEAD') != 'HEAD':
        raise Blocked('not_detached', 'Release checkout must remain detached; no branch will be moved.')


def sync(root, *, open_xcode=False, check_process=build_active, expected_remote=REMOTE):
    """expected_remote/check_process are injectable only for disposable regression fixtures."""
    root = root.resolve()
    control = root / '.sync'
    checkout = root / 'checkout'
    report = {'checked_at': datetime.now(timezone.utc).isoformat(),
              'release_approval': 'NOT APPROVED: source synchronization only'}
    # Do not create a new release area implicitly, or follow control-file symlinks.
    if not control.is_dir() or control.is_symlink():
        return dict(report, status='not_configured', message='Dedicated release area is not configured.')
    try:
        with release_lock(control):
            try:
                settings_path = control / 'settings.json'
                if settings_path.is_symlink():
                    raise Blocked('configuration', 'Release settings must be a regular local file.')
                settings = json.loads(settings_path.read_text())
                if (not isinstance(settings, dict) or settings.get('schema') != 1 or settings.get('checkout') != str(checkout)
                        or not re.fullmatch('[0-9a-f]{40}', settings.get('last_synced_sha', ''))):
                    raise Blocked('configuration', 'Release provenance settings are invalid.')
                if (checkout.is_symlink() or not (checkout / '.git').is_dir()
                        or (checkout / '.git').is_symlink()
                        or Path(git(checkout, 'rev-parse', '--show-toplevel')).resolve() != checkout
                        or Path(git(checkout, 'rev-parse', '--path-format=absolute', '--git-common-dir')).resolve() != checkout / '.git'
                        or git(checkout, 'config', '--local', '--get', 'xjournal.releaseSync') != 'true'
                        or git(checkout, 'remote', 'get-url', 'origin') != expected_remote):
                    raise Blocked('identity', 'Not the configured independent release clone.')
                check_idle(root, checkout, check_process)
                original = git(checkout, 'rev-parse', 'HEAD')
                if original != settings['last_synced_sha']:
                    raise Blocked('pinned', 'HEAD changed outside sync; review the pinned source manually.')
                try:
                    git(checkout, 'fetch', '--no-tags', '--no-recurse-submodules', 'origin',
                        '+refs/heads/main:refs/remotes/origin/main', timeout=40)
                except Blocked:
                    raise Blocked('fetch_failed', 'GitHub fetch failed (offline, access or remote error). Existing source is preserved.')
                target = git(checkout, 'rev-parse', '--verify', 'refs/remotes/origin/main^{commit}')
                report.update(previous_sha=original, fetched_main_sha=target)
                try:
                    git(checkout, 'merge-base', '--is-ancestor', original, target)
                except Blocked:
                    raise Blocked('history_changed', 'Main no longer descends from the last synced commit; manual review required.')
                if any(line.startswith('160000 ') for line in git(checkout, 'ls-tree', '-r', target).splitlines()):
                    raise Blocked('submodules', 'New submodule dependencies require explicit setup; source is unchanged.')
                check_idle(root, checkout, check_process)
                if git(checkout, 'rev-parse', 'HEAD') != original:
                    raise Blocked('pinned', 'HEAD changed during fetch; source is preserved for review.')
                if target != original:
                    git(checkout, 'checkout', '--detach', '--no-overwrite-ignore', target)
                if (git(checkout, 'rev-parse', 'HEAD') != target
                        or git(checkout, 'rev-parse', 'refs/remotes/origin/main') != target
                        or git(checkout, 'status', '--porcelain=v1', '--untracked-files=all')):
                    raise Blocked('verification', 'Final source verification failed; no automatic reset will be attempted.')
                settings.update(last_synced_sha=target, last_synced_at=report['checked_at'])
                atomic_json(settings_path, settings)
                report.update(status='synced', current_sha=target,
                              message='Verified clean detached HEAD matches freshly fetched origin/main.')
                atomic_json(control / 'status.json', report)
                if open_xcode:
                    # Keep the same lock until Xcode quits. launchd cannot update an open release session.
                    if check_process():
                        raise Blocked('build_active', 'Xcode started during sync; open was skipped.')
                    subprocess.run(['/usr/bin/open', '-W', '-a', 'Xcode',
                                    str(checkout / 'MirrorJournal.xcodeproj')], check=True)
                return report
            except Blocked as error:
                report.update(status=error.reason, message=error.message)
            except (OSError, ValueError, TypeError, subprocess.SubprocessError):
                report.update(status='local_error', message='Local sync failed; inspect configuration without resetting the checkout.')
            atomic_json(control / 'status.json', report)
    except Blocked as error:
        report.update(status=error.reason, message=error.message)
    except OSError:
        report.update(status='local_error', message='Release lock/status is unavailable; no automatic repair attempted.')
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--open-xcode', action='store_true')
    arguments = parser.parse_args()
    result = sync(arguments.root, open_xcode=arguments.open_xcode)
    print(json.dumps(result, indent=2))
    raise SystemExit(0 if result['status'] == 'synced' else 1)
