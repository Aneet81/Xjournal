import os
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('vercel_ignore_build.sh').resolve()


def dashboard_command():
    return Path(__file__).with_name('vercel_ignore_command.txt').read_text().strip()


class VercelIgnoreTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.repo = self.root / 'source'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.name', 'Synthetic test')
        self.git('config', 'user.email', 'test@example.invalid')
        (self.repo / 'admin').mkdir()
        self.commit('admin/app.js', 'original')
        (self.repo / 'scripts').mkdir()
        self.commit('scripts/vercel_ignore_build.sh', SCRIPT.read_text())
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.git('update-ref', 'refs/remotes/origin/main', self.base)
        self.git('checkout', '-q', '-b', 'feature')

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.repo, text=True, stderr=subprocess.DEVNULL)

    def commit(self, path, content):
        (self.repo / path).write_text(content)
        self.git('add', path)
        self.git('commit', '-qm', 'Synthetic change')

    def run_rule(self, previous='', branch='feature', environment='preview', dashboard=False):
        env = dict(os.environ, VERCEL_GIT_PREVIOUS_SHA=previous,
                   VERCEL_GIT_COMMIT_REF=branch, VERCEL_ENV=environment,
                   GIT_ALLOW_PROTOCOL='file', GIT_TERMINAL_PROMPT='0')
        command = ['sh', '-c', dashboard_command()] if dashboard else ['sh', str(SCRIPT)]
        result = subprocess.run(command, cwd=self.repo, env=env, capture_output=True, text=True, timeout=15)
        self.assertIn(result.returncode, (0, 1), result.stderr)
        return result.returncode

    def test_first_preview_builds_without_previous_deployment(self):
        self.commit('notes.md', 'documentation')
        self.assertEqual(self.run_rule(), 1)

    def test_responses_task_branch_skips_even_first_preview_and_hosting_changes(self):
        self.commit('admin/app.js', 'changed')
        for dashboard in (False, True):
            self.assertEqual(self.run_rule(branch='codex/responses-sideband-foundation', dashboard=dashboard), 0)
            self.assertEqual(self.run_rule(previous='missing-object', branch='codex/responses-sideband-foundation', dashboard=dashboard), 0)

    def test_new_branch_compares_all_changes_not_only_last_commit(self):
        self.commit('admin/app.js', 'changed')
        self.commit('notes.md', 'documentation')
        self.assertEqual(self.run_rule(), 1)
        self.assertEqual(self.run_rule(previous='missing-object'), 1)
        # The last commit changes only docs; the full deployed-baseline diff
        # must still include the earlier dashboard change.
        self.assertEqual(self.run_rule(self.base, dashboard=True), 1)

    def test_existing_deployment_comparison_is_preserved(self):
        self.commit('notes.md', 'documentation')
        self.assertEqual(self.run_rule(self.base), 0)
        self.commit('admin/app.js', 'changed')
        self.assertEqual(self.run_rule(self.base), 1)

    def test_production_and_existing_branch_holds_precede_admin_comparison(self):
        self.commit('admin/app.js', 'changed')
        self.assertEqual(self.run_rule(self.base, environment='production'), 0)
        self.assertEqual(self.run_rule(self.base, branch='main'), 0)
        self.assertEqual(self.run_rule(self.base, branch='codex/unified-implementation'), 0)

    def test_unavailable_history_builds_preview_instead_of_skipping(self):
        self.git('update-ref', '-d', 'refs/remotes/origin/main')
        self.commit('notes.md', 'documentation')
        self.assertEqual(self.run_rule(), 1)

    def test_shallow_new_branch_builds_without_remote_credentials(self):
        self.git('update-ref', '-d', 'refs/remotes/origin/main')
        self.commit('admin/app.js', 'changed')
        for i in range(12):
            self.commit('notes.md', str(i))
        clone = self.root / 'clone'
        subprocess.run(['git', 'clone', '-q', '--depth=2', '--single-branch', '--branch=feature',
                        self.repo.as_uri(), str(clone)], check=True)
        self.repo = clone
        self.git('remote', 'remove', 'origin')
        self.assertEqual(self.run_rule(dashboard=True), 1)

    def test_older_branch_without_script_skips_and_command_fits_setting(self):
        (self.repo / 'scripts/vercel_ignore_build.sh').unlink()
        self.commit('admin/app.js', 'changed')
        self.assertLessEqual(len(dashboard_command()), 256)
        self.assertEqual(self.run_rule(dashboard=True), 0)
        self.assertEqual(self.run_rule(environment='production', dashboard=True), 0)

    def test_hosting_configuration_change_builds(self):
        self.commit('vercel.json', '{}')
        self.assertEqual(self.run_rule(self.base), 1)

    def test_root_hosting_publishes_only_dashboard_with_existing_headers(self):
        root = SCRIPT.parent.parent
        config = json.loads((root / 'vercel.json').read_text())
        existing = json.loads((root / 'admin/vercel.json').read_text())
        self.assertEqual(config['outputDirectory'], 'admin')
        self.assertEqual(config['headers'], existing['headers'])
        self.assertEqual(config['installCommand'], '')
        self.assertEqual(config['buildCommand'], '')

    def test_exact_dashboard_form_keeps_new_branch_and_production_behavior(self):
        self.commit('notes.md', 'documentation')
        self.assertEqual(self.run_rule(dashboard=True), 1)
        self.commit('admin/app.js', 'changed')
        self.assertEqual(self.run_rule(dashboard=True), 1)
        self.assertEqual(self.run_rule(environment='production', dashboard=True), 0)
        self.assertEqual(self.run_rule(branch='main', dashboard=True), 0)


if __name__ == '__main__':
    unittest.main()
