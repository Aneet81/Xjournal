"""Offline workflow contract; no GitHub dispatch, Xcode, keys or service calls."""
import json
from pathlib import Path
import re
import subprocess
import unittest

WORKFLOW = Path(__file__).resolve().parents[1] / '.github/workflows/prepare-release-candidate.yml'


class WorkflowContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = WORKFLOW.read_text()
        cls.workflow = json.loads(subprocess.check_output(
            ['ruby', '-ryaml', '-rjson', '-e', 'puts JSON.generate(YAML.load_file(ARGV[0]))', str(WORKFLOW)], text=True))

    def test_manual_main_only_and_read_only(self):
        w = self.workflow
        self.assertEqual(set(w.get('on', w.get('true'))), {'workflow_dispatch'})
        self.assertEqual(w['permissions'], {'contents': 'read'})
        self.assertEqual(w['jobs']['prepare']['if'], "github.ref == 'refs/heads/main' && inputs.approval_confirmed")
        self.assertEqual(w['jobs']['prepare']['runs-on'], 'macos-26')
        self.assertEqual(w['jobs']['prepare']['timeout-minutes'], 45)
        for step in w['jobs']['prepare']['steps']:
            if 'uses' in step:
                self.assertRegex(step['uses'], r'^actions/checkout@[0-9a-f]{40}$')
                self.assertFalse(step['with']['persist-credentials'])
                self.assertEqual(step['with']['fetch-depth'], 0)
        self.assertNotIn('secrets.', self.text)
        self.assertNotIn('upload-artifact', self.text)

    def test_every_shell_body_parses_without_execution(self):
        for step in self.workflow['jobs']['prepare']['steps']:
            if 'run' in step:
                subprocess.run(['bash', '-n'], input=step['run'], text=True, check=True)
                # Compile embedded Python, without executing it.
                for code in re.findall(r"python3 - <<'([^']+)'\n(.*?)\n\1(?:\n|$)", step['run'], re.S):
                    compile(code[1], '<workflow-python>', 'exec')

    def test_unsigned_compilation_and_existing_privacy_gates(self):
        self.assertIn('test -f scripts/verify_release_artifact.py', self.text)
        self.assertIn('test -f scripts/test_privacy_manifest.py', self.text)
        self.assertIn('python3 scripts/verify_release_artifact.py --privacy-only --bundle', self.text)
        commands = '\n'.join(s.get('run', '') for s in self.workflow['jobs']['prepare']['steps'])
        builds = [line for line in commands.splitlines() if line.strip().startswith('xcodebuild ') and '-resolvePackageDependencies' not in line and '-version' not in line and '-showsdks' not in line]
        self.assertEqual(len(builds), 2)
        for line in builds:
            self.assertIn('CODE_SIGNING_ALLOWED=NO', line)
            self.assertIn('CODE_SIGNING_REQUIRED=NO', line)
            self.assertIn('SUPABASE_URL=https://invalid.example', line)
        self.assertNotRegex(commands, r'xcodebuild\s+(?:test|archive|exportArchive)(?:\s|$)')
        self.assertNotIn('git push', commands)
        self.assertNotIn('codesign ', commands)


if __name__ == '__main__':
    unittest.main()
