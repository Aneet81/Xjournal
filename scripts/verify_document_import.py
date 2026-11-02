"""Read-only import verification. Prints counts/date+field failures, never journal text.

Private inputs: reviewed batch JSON, pre-import phone snapshot JSON, post-import
SQLite store (+ WAL), optional native get_spreadsheet_cells response JSON.
"""
import argparse
import json
import sqlite3
from collections import Counter
from datetime import date, timedelta
from pathlib import Path

FIELDS = ['wakeUp', 'studyHours', 'workHours', 'didRight', 'learned', 'forTomorrow', 'journal', 'didWrong', 'bedtime']
COLUMNS = ['ZWAKEUP', 'ZSTUDYHOURS', 'ZWORKHOURS', 'ZDIDRIGHT', 'ZLEARNED', 'ZFORTOMORROW', 'ZJOURNAL', 'ZDIDWRONG', 'ZBEDTIME']


def phone_snapshot(path):
    connection = sqlite3.connect(path)
    try:
        if connection.execute('pragma quick_check').fetchone()[0] != 'ok': raise ValueError('Invalid database backup')
        connection.row_factory = sqlite3.Row
        return {row['ZDAYKEY']: {'fields': {f: row[col] or '' for f, col in zip(FIELDS, COLUMNS)}, 'rating': row['ZRATING']}
                for row in connection.execute('select * from ZDAILYENTRY')}
    finally: connection.close()


def cell_text(cell):
    return cell.get('formattedValue', cell.get('userEnteredValue', {}).get('stringValue', ''))


def cell_matches(cell, expected):
    # Prefer exact original literal text; formatted display is authoritative for native numeric cells.
    return cell.get('userEnteredValue', {}).get('stringValue') == expected or cell_text(cell) == expected


def sheet_rows(data):
    rows = {}
    duplicates = []
    for sheet in data['sheets']:
        if sheet['properties']['title'] != 'Journal': continue
        for block in sheet.get('data', []):
            for row in block.get('rowData', []):
                cells = row.get('values', [])
                if not cells: continue
                label = cell_text(cells[0])
                if label in ['', 'Date']: continue
                try:
                    if '-' in label: day = date.fromisoformat(label).isoformat()
                    else:
                        month, day_number, year = map(int, label.split('/'))
                        day = date(year + 2000 if year < 100 else year, month, day_number).isoformat()
                except (ValueError, TypeError): raise ValueError('Unrecognized live Sheet date')
                if day in rows: duplicates.append(day)
                rows[day] = (cells + [{}] * 12)[:12]
    if duplicates: raise ValueError('Duplicate Sheet dates: ' + ','.join(sorted(set(duplicates))))
    return rows


def verify(batch, before, after, sheet=None, sheet_before=None):
    errors = []
    expected = {row['date']: row['desired'] for row in batch['entries']}
    for day, desired in expected.items():
        if after.get(day) != desired: errors.append({'date': day, 'area': 'phone'})
    for day, original in before.items():
        if day not in expected and after.get(day) != original: errors.append({'date': day, 'area': 'untouched phone entry'})
    expected_dates = set(before) | set(expected)
    if set(after) != expected_dates: errors.append({'area': 'phone date coverage'})
    report = {'phoneDates': len(after), 'importDatesVerified': len(expected), 'fieldsAndRatingsChecked': len(expected) * 10,
              'untouchedDatesChecked': len(set(before) - set(expected))}
    if sheet is not None:
        for day, desired in expected.items():
            if day not in sheet: errors.append({'date': day, 'area': 'missing Sheet row'}); continue
            for col, field in enumerate(FIELDS, 1):
                if not cell_matches(sheet[day][col], desired['fields'][field]): errors.append({'date': day, 'field': field, 'area': 'Sheet'})
            rating = '' if desired['rating'] is None else str(desired['rating'])
            if not cell_matches(sheet[day][10], rating): errors.append({'date': day, 'field': 'rating', 'area': 'Sheet'})
        for day, original in (sheet_before or {}).items():
            if day in expected: continue
            if day not in sheet or [cell_text(c) for c in sheet[day][:11]] != [cell_text(c) for c in original[:11]]:
                errors.append({'date': day, 'area': 'untouched Sheet entry'})
        report['sheetDates'] = len(sheet)
    report['errors'] = errors
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--batch', type=Path, required=True)
    parser.add_argument('--before', type=Path, required=True)
    parser.add_argument('--phone-store', type=Path, required=True)
    parser.add_argument('--sheet', type=Path)
    parser.add_argument('--sheet-before', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    load = lambda p: json.loads(p.read_text())
    report = verify(load(args.batch), load(args.before), phone_snapshot(args.phone_store),
                    sheet_rows(load(args.sheet)) if args.sheet else None,
                    sheet_rows(load(args.sheet_before)) if args.sheet_before else None)
    if args.report: args.report.write_text(json.dumps(report, indent=2)); args.report.chmod(0o600)
    print(json.dumps(report))
    raise SystemExit(bool(report['errors']))


if __name__ == '__main__': main()
