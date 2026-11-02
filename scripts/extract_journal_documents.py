"""Lossless table-cell extraction with explicit date assignments; outputs private JSON only.

Usage: python3 scripts/extract_journal_documents.py --rules private-rules.json
       --output private-extraction.json journal.docx other.docx rating.docx
Never commit source documents, rules, extracted text or manifests.
"""
import argparse
import hashlib
import json
import re
import zipfile
from datetime import date
from pathlib import Path
from xml.etree import ElementTree as ET

NS = {'w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'}
FIELDS = ['wakeUp', 'studyHours', 'workHours', 'didRight', 'learned', 'forTomorrow', 'journal', 'didWrong', 'bedtime']
MONTHS = {name: i for i, names in enumerate([
    ['jan', 'january'], ['feb', 'february'], ['mar', 'march'], ['apr', 'april'], ['may'],
    ['jun', 'june'], ['jul', 'july'], ['aug', 'august'], ['sep', 'sept', 'september'],
    ['oct', 'october'], ['nov', 'november'], ['dec', 'december']], 1) for name in names}
MONTH_PATTERN = '|'.join(sorted(MONTHS, key=len, reverse=True))
PURE_DATE = re.compile(r'^(?:(?:' + MONTH_PATTERN + r')\s*)?\d{1,2}(?:\s*(?:mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?))?$', re.I)


def cell_text(cell):
    paragraphs = []
    for paragraph in cell.findall('./w:p', NS):
        pieces = []
        for node in paragraph.iter():
            tag = node.tag.rsplit('}', 1)[-1]
            if tag == 't': pieces.append(node.text or '')
            elif tag in ('br', 'cr'): pieces.append('\n')
            elif tag == 'tab': pieces.append('\t')
        paragraphs.append(''.join(pieces))
    return '\n'.join(paragraphs).strip()


def extract(paths, rules):
    year = rules['year']
    rows_by_date = {}
    pending = []
    manifest = []
    source_hashes = {}
    source_metadata = {}

    def add(day, field, value, source):
        record = rows_by_date.setdefault(day, {'date': day, 'parts': {f: [] for f in FIELDS}, 'rating': None, 'sources': []})
        record['sources'].append({**source, 'field': field})
        if field == 'rating':
            if record['rating'] is not None and record['rating'] != value:
                raise ValueError(f'Conflicting explicit ratings on {day}; resolve before import')
            record['rating'] = value
        elif value and value not in record['parts'][field]:
            record['parts'][field].append(value)

    for path in paths:
        source_hashes[path.name] = hashlib.sha256(path.read_bytes()).hexdigest()
        with zipfile.ZipFile(path) as archive:
            root = ET.fromstring(archive.read('word/document.xml'))
        tables = root.findall('./w:body/w:tbl', NS)
        if len(tables) != 1: raise ValueError(f'{path.name}: expected one table, found {len(tables)}')
        body_text = [''.join(n.text or '' for n in p.iter() if n.tag.endswith('}t')).strip()
                     for p in root.findall('./w:body/w:p', NS)]
        source_metadata[path.name] = [text for text in body_text if text]
        for text in source_metadata[path.name]:
            if text.casefold() != 'journal entries' and not re.fullmatch(r'.+\|\s*\d+ entries', text):
                pending.append({'file': path.name, 'row': 0, 'text': text, 'reason': 'Undated text outside table'})
        rows = [[cell_text(c) for c in tr.findall('./w:tc', NS)] for tr in tables[0].findall('./w:tr', NS)]
        is_rating = len(rows[0]) == 3 and rows[0][0].casefold() == 'all day'
        if not is_rating and (len(rows[0]) != 10 or str(year) not in rows[0][0]):
            raise ValueError(f'{path.name}: unexpected headers/year')
        width = 3 if is_rating else 10
        month = None
        blocked_month = False
        for index, row in enumerate(rows):
            row_number = index + 1
            if len(row) != width: raise ValueError(f'{path.name} row {row_number}: unexpected cell width')
            source = {'file': path.name, 'row': row_number}
            item = {**source, 'cells': row, 'dates': [], 'disposition': 'header' if index == 0 else 'unresolved'}
            manifest.append(item)
            if index == 0: continue
            if not any(row): item['disposition'] = 'empty'; continue
            label = row[1] if is_rating else row[0]
            override = rules.get('assignments', {}).get(path.name, {}).get(str(row_number))
            days = []
            reason = None
            if override:
                days = override['dates']
                if not days: reason = override.get('reason', 'Owner held for clarification')
                elif not is_rating:
                    month = date.fromisoformat(days[-1]).month
                    blocked_month = False
            elif is_rating:
                match = re.match(r'^([A-Za-z]+)\s+(\d{1,2}),\s*(\d{4})\b', label)
                if not match or match[1].casefold() not in MONTHS: reason = 'Unrecognized rating date'
                elif int(match[3]) != year: raise ValueError('Rating year differs from requested year')
                else: days = [date(year, MONTHS[match[1].casefold()], int(match[2])).isoformat()]
            else:
                explicit = re.match(r'^(' + MONTH_PATTERN + r')\s*(\d{1,2})\b', label, re.I)
                numbered = re.match(r'^(\d{1,2})\b', label)
                if explicit:
                    next_month = MONTHS[explicit[1].casefold()]
                    if month is not None and next_month < month:
                        blocked_month = True
                        reason = 'Month moves backwards; owner date correction required'
                    else: month = next_month
                    day = int(explicit[2])
                elif numbered and not re.fullmatch(r'\d+\s+days?\s+gone', label, re.I): day = int(numbered[1])
                else: day = None; reason = 'Blank date or period note needs explicit assignment'
                if blocked_month: reason = reason or 'Following ambiguous month label'
                if day is not None and month is not None and not reason:
                    days = [date(year, month, day).isoformat()]
            for day in days:
                assert date.fromisoformat(day).year == year
            if not days and override and override.get('empty', False):
                item['disposition'] = 'owner_unjournaled'
                item['reason'] = override.get('reason', 'Owner confirmed no journal')
                continue
            if not days:
                item['disposition'] = 'pending'
                pending.append({**source, 'label': label, 'cells': row, 'reason': reason or 'Unassigned'})
                continue
            item['dates'] = days
            item['disposition'] = 'assigned'
            for day in days:
                rows_by_date.setdefault(day, {'date': day, 'parts': {f: [] for f in FIELDS}, 'rating': None, 'sources': []})
                if is_rating:
                    if row[0]:
                        if not re.fullmatch(r'[0-5]', row[0]): raise ValueError(f'Invalid all-day rating: row {row_number}')
                        rating = int(row[0])
                        if rating == 0 and not rules.get('allow_zero_rating', False):
                            pending.append({**source, 'label': label, 'field': 'rating', 'value': 0, 'reason': 'Zero rating pending owner decision'})
                        else: add(day, 'rating', rating, source)
                    add(day, 'journal', row[2], source)
                else:
                    for field, value in zip(FIELDS, row[1:]): add(day, field, value, source)
                    if label and not PURE_DATE.fullmatch(re.sub(r'\s+', ' ', label)):
                        add(day, 'journal', label, {**source, 'note': 'Original date-cell annotation'})
    entries = []
    for day, record in sorted(rows_by_date.items()):
        parts = record.pop('parts')
        fields = {field: '\n\n'.join(values) for field, values in parts.items()}
        entries.append({**record, 'fields': fields, 'sourceParts': parts})
    # Every source row has an explicit disposition; every assigned nonempty cell survives by date/field.
    by_day = {entry['date']: entry for entry in entries}
    for row in manifest:
        assert row['disposition'] in ['header', 'empty', 'pending', 'assigned', 'owner_unjournaled']
        if row['disposition'] != 'assigned': continue
        is_rating = len(row['cells']) == 3
        for day in row['dates']:
            if is_rating:
                assert row['cells'][2] in by_day[day]['fields']['journal']
            else:
                for field, value in zip(FIELDS, row['cells'][1:]):
                    assert value in by_day[day]['fields'][field], (row['file'], row['row'], day, field)
    return {'year': year, 'sourceMetadata': source_metadata, 'sourceSHA256': source_hashes, 'entries': entries, 'pending': pending, 'manifest': manifest,
            'counts': {'sourceRows': len(manifest), 'sourceCells': sum(len(r['cells']) for r in manifest),
                       'dates': len(entries), 'ratedDates': sum(e['rating'] is not None for e in entries),
                       'pending': len(pending), 'ownerUnjournaledRows': sum(r['disposition'] == 'owner_unjournaled' for r in manifest)}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rules', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('documents', type=Path, nargs='+')
    args = parser.parse_args()
    result = extract(args.documents, json.loads(args.rules.read_text()))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2))
    args.output.chmod(0o600)
    print(json.dumps(result['counts']))


if __name__ == '__main__': main()
