"""Synthetic extraction tests; never reads the owner's actual documents."""
import tempfile
import unittest
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

from extract_journal_documents import FIELDS, extract


class DocumentExtractionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.directory = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)

    def document(self, name, rows):
        uri = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
        root = ET.Element('{%s}document' % uri)
        body = ET.SubElement(root, '{%s}body' % uri)
        table = ET.SubElement(body, '{%s}tbl' % uri)
        for values in rows:
            row = ET.SubElement(table, '{%s}tr' % uri)
            for text in values:
                cell = ET.SubElement(row, '{%s}tc' % uri)
                paragraph = ET.SubElement(cell, '{%s}p' % uri)
                run = ET.SubElement(paragraph, '{%s}r' % uri)
                ET.SubElement(run, '{%s}t' % uri).text = text
        path = self.directory / name
        with zipfile.ZipFile(path, 'w') as archive:
            archive.writestr('word/document.xml', ET.tostring(root))
        return path

    def journal_row(self, label, text):
        row = [label] + [''] * 9
        row[7] = text
        return row

    def testBackwardMonthAndBlankDatesStayPendingUntilExplicitAssignment(self):
        path = self.document('journal.docx', [['Date 2026'] + FIELDS,
            self.journal_row('Sep 30', 'September words'), self.journal_row('August 1', 'October words'),
            self.journal_row('2', 'Second day'), self.journal_row('', 'Undated words')])
        first = extract([path], {'year': 2026})
        self.assertEqual([e['date'] for e in first['entries']], ['2026-09-30'])
        self.assertEqual(len(first['pending']), 3)
        rules = {'year': 2026, 'assignments': {'journal.docx': {'3': {'dates': ['2026-10-01']}}}}
        corrected = extract([path], rules)
        self.assertEqual([e['date'] for e in corrected['entries']], ['2026-09-30', '2026-10-01', '2026-10-02'])
        self.assertEqual(corrected['entries'][1]['fields']['journal'], 'October words')
        self.assertEqual(len(corrected['pending']), 1)
        rules['assignments']['journal.docx']['3']['dates'] = ['2026-08-01']
        august = extract([path], rules)
        self.assertEqual([e['date'] for e in august['entries']], ['2026-08-01', '2026-08-02', '2026-09-30'])

    def testOwnerConfirmedEmptyRowsStayInManifestWithoutInventedDates(self):
        path = self.document('journal.docx', [['Date 2026'] + FIELDS,
            self.journal_row('Jan 1', 'A real record'), self.journal_row('gap', 'Original period note')])
        rules = {'year': 2026, 'assignments': {'journal.docx': {'3': {'dates': [], 'empty': True}}}}
        result = extract([path], rules)
        self.assertEqual(result['counts']['ownerUnjournaledRows'], 1)
        self.assertEqual(result['pending'], [])
        self.assertEqual(result['manifest'][2]['cells'][7], 'Original period note')
        self.assertEqual(len(result['entries']), 1)

    def testIdenticalWordsOnDifferentDatesStayOnBothDates(self):
        path = self.document('journal.docx', [['Date 2026'] + FIELDS,
            self.journal_row('Jan 1', 'Same words'), self.journal_row('2', 'Same words'),
            self.journal_row('2', 'Other words')])
        result = extract([path], {'year': 2026})
        self.assertEqual(result['entries'][0]['fields']['journal'], 'Same words')
        self.assertEqual(result['entries'][1]['fields']['journal'], 'Same words\n\nOther words')

    def testRatingsUseExplicitDatesKeepMissingAndPreserveDuplicateDayText(self):
        path = self.document('rating.docx', [['All day', 'Date', 'journal'],
            ['4', 'Mar 22, 2026 12:00 am', 'First'], ['', 'Mar 22, 2026 12:00 am', 'Second'],
            ['0', 'Jan 5, 2026 12:00 am', ''], ['', 'Apr 2, 2026 12:00 am', 'Missing rating']])
        result = extract([path], {'year': 2026})
        entries = {e['date']: e for e in result['entries']}
        self.assertEqual(entries['2026-03-22']['rating'], 4)
        self.assertEqual(entries['2026-03-22']['fields']['journal'], 'First\n\nSecond')
        self.assertIsNone(entries['2026-01-05']['rating'])
        self.assertIsNone(entries['2026-04-02']['rating'])
        accepted_zero = extract([path], {'year': 2026, 'allow_zero_rating': True})
        self.assertEqual(accepted_zero['entries'][0]['rating'], 0)

    def testConflictingRatingsAreNeverSilentlyOverwritten(self):
        path = self.document('rating.docx', [['All day', 'Date', 'journal'],
            ['4', 'Mar 22, 2026 12:00 am', ''], ['3', 'Mar 22, 2026 12:00 am', '']])
        with self.assertRaises(ValueError): extract([path], {'year': 2026})


if __name__ == '__main__': unittest.main()
