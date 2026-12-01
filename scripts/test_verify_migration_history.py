import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from verify_migration_history import verify


class MigrationHistoryTests(unittest.TestCase):
    def test_exact_identity_and_separately_reviewed_payload(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'supabase/migrations').mkdir(parents=True)
            file = root / 'supabase/migrations/20260101000000_synthetic.sql'
            file.write_text("select 'semi;colon';\n")
            recorded = "select 'semi;colon'"
            entry = {'version': '20260101000000', 'name': 'synthetic',
                     'file': file.relative_to(root).as_posix(),
                     'file_sha256': hashlib.sha256(file.read_bytes()).hexdigest(),
                     'recorded_sql_sha256': hashlib.sha256(recorded.encode()).hexdigest()}
            (root / 'supabase/migration-history.json').write_text(json.dumps({'entries': [entry]}))
            history = {'rows': [{'migration': {'version': entry['version'], 'name': 'synthetic', 'statements': [recorded]}}]}
            self.assertTrue(verify(root, history)['matched'])
            history['rows'][0]['migration']['statements'] = ["select 'semicolon'"]
            self.assertFalse(verify(root, history)['matched'])
            history['rows'][0]['migration']['statements'] = [recorded]
            history['rows'][0]['migration']['version'] = '20260102000000'
            self.assertFalse(verify(root, history)['matched'])
            history['rows'][0]['migration']['version'] = entry['version']
            file.write_text("select 'changed';")
            self.assertFalse(verify(root, history)['matched'])


if __name__ == '__main__':
    unittest.main()
