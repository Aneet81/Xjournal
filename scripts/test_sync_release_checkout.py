"""Real disposable Git remotes; no app launch, app data, network or build."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import sync_release_checkout as syncer


class ReleaseSyncTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='release-sync-test-')
        self.addCleanup(self.temporary.cleanup)
        self.area = Path(self.temporary.name).resolve()
        self.remote = self.area / 'remote.git'
        self.source = self.area / 'source'
        self.root = self.area / 'release'
        self.checkout = self.root / 'checkout'
        self.control = self.root / '.sync'
        self.control.mkdir(parents=True)
        self.git(self.area, 'init', '--bare', str(self.remote))
        self.git(self.area, 'init', '-b', 'main', str(self.source))
        self.git(self.source, 'config', 'user.name', 'Synthetic Test')
        self.git(self.source, 'config', 'user.email', 'synthetic@example.invalid')
        (self.source / '.gitignore').write_text('ignored.txt\n')
        (self.source / 'journal-code.txt').write_text('synthetic source, no user data\n')
        self.git(self.source, 'add', '.')
        self.git(self.source, 'commit', '-m', 'Synthetic baseline')
        self.git(self.source, 'remote', 'add', 'origin', str(self.remote))
        self.git(self.source, 'push', 'origin', 'main')
        self.git(self.root, 'clone', '--no-checkout', '--single-branch', '--branch', 'main',
                 str(self.remote), str(self.checkout))
        self.git(self.checkout, 'checkout', '--detach', 'origin/main')
        self.git(self.checkout, 'config', 'xjournal.releaseSync', 'true')
        self.initial = self.head()
        self.settings = self.control / 'settings.json'
        self.settings.write_text(json.dumps({'schema': 1, 'checkout': str(self.checkout),
                                             'last_synced_sha': self.initial}))

    def git(self, root, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(root), *args],
                                       text=True, stderr=subprocess.DEVNULL).strip()

    def head(self):
        return self.git(self.checkout, 'rev-parse', 'HEAD')

    def advance(self):
        (self.source / 'journal-code.txt').write_text('updated synthetic source\n')
        self.git(self.source, 'add', '.')
        self.git(self.source, 'commit', '-m', 'Synthetic update')
        self.git(self.source, 'push', 'origin', 'main')
        return self.git(self.source, 'rev-parse', 'HEAD')

    def run_sync(self, **kwargs):
        return syncer.sync(self.root, expected_remote=str(self.remote),
                           check_process=kwargs.pop('check_process', lambda: False), **kwargs)

    def assert_held(self, reason, **kwargs):
        result = self.run_sync(**kwargs)
        self.assertEqual(result['status'], reason, result)
        self.assertEqual(self.head(), self.initial)
        self.assertEqual(json.loads(self.settings.read_text())['last_synced_sha'], self.initial)
        return result

    def test_fast_forward_matches_fresh_main_and_leaves_development_untouched(self):
        target = self.advance()
        (self.source / 'untracked-development.txt').write_text('preserve me')
        before = self.git(self.source, 'status', '--porcelain=v1')
        source_head = self.git(self.source, 'rev-parse', 'HEAD')
        result = self.run_sync()
        self.assertEqual(result['status'], 'synced', result)
        self.assertEqual(self.head(), target)
        self.assertEqual(self.git(self.checkout, 'rev-parse', 'origin/main'), target)
        self.assertEqual(self.git(self.checkout, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD')
        self.assertEqual(self.git(self.source, 'status', '--porcelain=v1'), before)
        self.assertEqual(self.git(self.source, 'rev-parse', 'HEAD'), source_head)
        self.assertIn('NOT APPROVED', result['release_approval'])

    def test_repeat_is_idempotent(self):
        self.assertEqual(self.run_sync()['status'], 'synced')
        self.assertEqual(self.run_sync()['status'], 'synced')
        self.assertEqual(self.head(), self.initial)

    def test_dirty_tracked_file_is_preserved(self):
        self.advance()
        path = self.checkout / 'journal-code.txt'
        path.write_text('local edit')
        self.assert_held('dirty')
        self.assertEqual(path.read_text(), 'local edit')

    def test_untracked_file_is_preserved(self):
        self.advance()
        path = self.checkout / 'local.txt'
        path.write_text('local only')
        self.assert_held('dirty')
        self.assertEqual(path.read_text(), 'local only')

    def test_local_branch_is_not_moved(self):
        self.advance()
        self.git(self.checkout, 'checkout', '-b', 'local-review')
        self.assert_held('not_detached')

    def test_active_build_skips_even_fetch(self):
        self.advance()
        self.assert_held('build_active', check_process=lambda: True)
        self.assertEqual(self.git(self.checkout, 'rev-parse', 'origin/main'), self.initial)

    def test_process_probe_failure_is_fail_closed(self):
        def failed():
            raise syncer.Blocked('process_check_failed', 'Unavailable process inventory')
        self.advance()
        self.assert_held('process_check_failed', check_process=failed)

    def test_process_parser_recognizes_xcode_and_new_build_service(self):
        for process in ('Xcode', 'xcodebuild', 'SWBBuildService', 'XCBBuildService'):
            with patch.object(syncer.subprocess, 'run', return_value=subprocess.CompletedProcess(
                    [], 0, stdout='/Applications/Xcode.app/' + process + '\n')):
                self.assertTrue(syncer.build_active())

    def test_real_probe_error_is_fail_closed(self):
        with patch.object(syncer.subprocess, 'run', side_effect=OSError):
            with self.assertRaises(syncer.Blocked):
                syncer.build_active()

    def test_build_starting_during_fetch_preserves_head(self):
        target = self.advance()
        answers = iter([False, True])
        self.assert_held('build_active', check_process=lambda: next(answers))
        self.assertEqual(self.git(self.checkout, 'rev-parse', 'origin/main'), target)

    def test_edit_during_fetch_preserves_source(self):
        self.advance()
        calls = []
        def edit_on_second_probe():
            calls.append(True)
            if len(calls) == 2:
                (self.checkout / 'journal-code.txt').write_text('concurrent edit')
            return False
        self.assert_held('dirty', check_process=edit_on_second_probe)
        self.assertEqual((self.checkout / 'journal-code.txt').read_text(), 'concurrent edit')

    def test_offline_remote_keeps_last_verified_checkout(self):
        self.advance()
        self.remote.rename(self.area / 'offline.git')
        self.assert_held('fetch_failed')
        self.assertEqual(self.git(self.checkout, 'rev-parse', 'origin/main'), self.initial)

    def test_force_rewritten_main_requires_review(self):
        self.git(self.source, 'checkout', '--orphan', 'replacement')
        self.git(self.source, 'commit', '-m', 'Unrelated synthetic history')
        self.git(self.source, 'push', '--force', 'origin', 'HEAD:main')
        self.assert_held('history_changed')

    def test_manual_pin_is_not_overwritten(self):
        self.advance()
        self.git(self.checkout, 'fetch', 'origin')
        self.git(self.checkout, 'checkout', '--detach', 'origin/main')
        pinned = self.head()
        self.assertEqual(self.run_sync()['status'], 'pinned')
        self.assertEqual(self.head(), pinned)

    def test_pause_preserves_source_and_prevents_fetch(self):
        self.advance()
        (self.control / 'PAUSE_SYNC').touch()
        self.assert_held('paused')
        self.assertEqual(self.git(self.checkout, 'rev-parse', 'origin/main'), self.initial)

    def test_ignored_file_collision_is_not_overwritten(self):
        self.advance()
        path = self.checkout / 'ignored.txt'
        path.write_text('local ignored value')
        (self.source / 'ignored.txt').write_text('new tracked fixture')
        self.git(self.source, 'add', '-f', 'ignored.txt')
        self.git(self.source, 'commit', '-m', 'Track previously ignored path')
        self.git(self.source, 'push', 'origin', 'main')
        self.assert_held('git_failed')
        self.assertEqual(path.read_text(), 'local ignored value')

    def test_unrelated_ignored_file_survives_update(self):
        target = self.advance()
        path = self.checkout / 'ignored.txt'
        path.write_text('local ignored value')
        self.assertEqual(self.run_sync()['status'], 'synced')
        self.assertEqual(self.head(), target)
        self.assertEqual(path.read_text(), 'local ignored value')

    def test_concurrent_sync_or_xcode_lock_prevents_changes(self):
        self.advance()
        with syncer.release_lock(self.control):
            self.assert_held('locked')

    def test_wrong_origin_is_rejected(self):
        self.git(self.checkout, 'remote', 'set-url', 'origin', '/not-the-project')
        self.assert_held('identity')

    def test_missing_clone_marker_is_rejected(self):
        self.git(self.checkout, 'config', '--unset', 'xjournal.releaseSync')
        self.assert_held('git_failed')

    def test_malformed_configuration_is_fail_closed(self):
        self.settings.write_text('[]')
        self.assertEqual(self.run_sync()['status'], 'configuration')
        self.assertEqual(self.head(), self.initial)

    def test_symlink_settings_are_rejected(self):
        original = self.control / 'original.json'
        self.settings.rename(original)
        self.settings.symlink_to(original)
        self.assertEqual(self.run_sync()['status'], 'configuration')
        self.assertEqual(self.head(), self.initial)

    def test_checkout_hook_is_not_executed(self):
        self.advance()
        hook = self.checkout / '.git/hooks/post-checkout'
        marker = self.area / 'hook-executed'
        hook.write_text('#!/bin/sh\ntouch "' + str(marker) + '"\n')
        hook.chmod(0o700)
        self.assertEqual(self.run_sync()['status'], 'synced')
        self.assertFalse(marker.exists())

    def test_new_submodule_is_held(self):
        self.git(self.source, 'update-index', '--add', '--cacheinfo',
                 '160000,' + self.initial + ',dependency')
        self.git(self.source, 'commit', '-m', 'Synthetic gitlink')
        self.git(self.source, 'push', 'origin', 'main')
        self.assert_held('submodules')

    def test_launcher_holds_lock_for_entire_xcode_session(self):
        target = self.advance()
        original_run = subprocess.run
        opened = []
        def launch(command, **kwargs):
            if command[0] == '/usr/bin/open':
                opened.append(command)
                self.assertEqual(self.head(), target)
                self.assertEqual(self.run_sync()['status'], 'locked')
                self.assertIn('-W', command)
                return subprocess.CompletedProcess(command, 0)
            return original_run(command, **kwargs)
        with patch.object(syncer.subprocess, 'run', side_effect=launch):
            self.assertEqual(self.run_sync(open_xcode=True)['status'], 'synced')
        self.assertEqual(len(opened), 1)
        self.assertEqual(self.run_sync()['status'], 'synced')


if __name__ == '__main__':
    unittest.main()
