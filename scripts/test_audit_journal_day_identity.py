import pathlib
import sqlite3
import tempfile
import unittest
import uuid
from audit_journal_day_identity import audit, valid_day


class DayAuditTests(unittest.TestCase):
    def test_read_only_legacy_evidence_and_holds_without_content_tables(self):
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / 'synthetic.sqlite'
            with sqlite3.connect(path) as c:
                c.executescript('''
                    create table ZVOICECONVERSATION(ZID blob,ZDATE real,ZISJOURNALSESSION integer);
                    create table ZVOICEJOURNALCONTRIBUTION(ZCONVERSATIONID blob,ZDAYKEY text);
                    create table ZDAILYENTRY(ZDATE real,ZDAYKEY text);
                ''')
                identifiers = [uuid.uuid4().bytes for _ in range(6)]
                c.executemany('insert into ZVOICECONVERSATION values(?,?,?)',
                              [(value, i, 1 if i < 5 else 0) for i, value in enumerate(identifiers)])
                c.executemany('insert into ZVOICEJOURNALCONTRIBUTION values(?,?)',
                              [(identifiers[0], '2026-11-05'), (identifiers[3], '2026-02-30')])
                c.executemany('insert into ZDAILYENTRY values(?,?)',
                              [(1, '2026-11-06'), (2, '2026-11-05'), (2, '2026-11-06'),
                               (0, '2026-11-04')])  # Weak collision cannot override receipt.
            before = path.read_bytes()
            report = audit(path)
            self.assertEqual(report['real_conversations'], 5)
            self.assertEqual(report['excluded_non_journal'], 1)
            self.assertEqual(report['resolved'], 2)
            self.assertEqual(report['held'], 3)
            self.assertEqual(report['evidence_counts'], dict(conflicting=1, invalid=1, missing=1,
                                                           pin_or_receipt=1, unique_exact_entry_date=1))
            self.assertEqual(path.read_bytes(), before)
            self.assertNotIn(str(uuid.UUID(bytes=identifiers[0])), str(report))
            with sqlite3.connect(path) as c:
                c.execute('alter table ZVOICECONVERSATION add column ZJOURNALDAYKEY text')
                c.execute('update ZVOICECONVERSATION set ZJOURNALDAYKEY=? where ZID=?',
                          ('2026-11-06', identifiers[0]))
            report = audit(path)
            self.assertEqual(report['evidence_counts']['conflicting'], 2)
            self.assertEqual(report['held'], 4)

    def test_strict_dates(self):
        for value in [None, '', '2026-2-03', '2026-02-30', '0000-01-01', '20261105', '２０２６-11-05']:
            self.assertFalse(valid_day(value), value)
        self.assertTrue(valid_day('2024-02-29'))


if __name__ == '__main__':
    unittest.main()
