import importlib.util
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('gate', Path(__file__).with_name('prepare_release_candidate.py'))
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class ProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.old = os.getcwd()
        os.chdir(self.tmp.name)
        self.git('init', '-q')
        self.git('config', 'user.email', 'synthetic@example.invalid')
        self.git('config', 'user.name', 'Synthetic')
        self.git('commit', '--allow-empty', '-qm', 'base')
        self.base = self.git('rev-parse', 'HEAD')
        self.git('commit', '--allow-empty', '-qm', 'main')
        self.main = self.git('rev-parse', 'HEAD')
        self.git('update-ref', 'refs/remotes/origin/main', self.main)
        self.git('tag', 'release-synthetic', self.base)
        self.git('tag', '-a', 'annotated-synthetic', self.base, '-m', 'synthetic')

    def tearDown(self):
        os.chdir(self.old)
        self.tmp.cleanup()

    def git(self, *args):
        return subprocess.check_output(['git', *args], text=True).strip()

    def test_main_and_ancestor(self):
        self.assertEqual(gate.validate(self.main)['candidate_sha'], self.main)
        self.assertEqual(gate.validate(self.base)['fetched_main_sha'], self.main)

    def test_lightweight_and_annotated_tags(self):
        for tag in ['release-synthetic', 'annotated-synthetic']:
            self.assertEqual(gate.validate(self.base, tag)['candidate_sha'], self.base)

    def test_reject_mismatched_or_missing_tag(self):
        for tag in ['release-synthetic', 'missing']:
            with self.assertRaises((ValueError, subprocess.CalledProcessError)):
                gate.validate(self.main, tag)

    def test_reject_feature_commit(self):
        self.git('commit', '--allow-empty', '-qm', 'unmerged')
        with self.assertRaises(ValueError):
            gate.validate(self.git('rev-parse', 'HEAD'))

    def test_reject_malformed_inputs(self):
        for sha in ['main', self.main[:8], '$(echo unsafe)', 'A' * 40]:
            with self.assertRaises(ValueError):
                gate.validate(sha)
        for tag in ['--help', '../main', 'x\ny', 'a..b']:
            with self.assertRaises((ValueError, subprocess.CalledProcessError)):
                gate.validate(self.main, tag)

    def test_reject_dirty_checkout(self):
        Path('untracked.txt').write_text('synthetic')
        with self.assertRaises(ValueError):
            gate.validate(self.main)


if __name__ == '__main__':
    unittest.main()
