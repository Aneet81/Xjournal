#!/usr/bin/env python3
"""Read a private SwiftData backup (+ WAL); emit field hashes, never diary words.

Use only for approved cloud readback verification. The output still contains private
record identifiers and must remain outside Git. Dates are Apple reference seconds.
"""
import argparse, base64, datetime, hashlib, json, pathlib, sqlite3, uuid, zoneinfo

def manifest(store, timezone):
    connection = sqlite3.connect('file:' + str(store.resolve()) + '?mode=ro', uri=True)
    connection.row_factory = sqlite3.Row
    if connection.execute('pragma quick_check').fetchone()[0] != 'ok':
        raise ValueError('Database integrity check failed')
    records = []
    def uid(value):
        return str(uuid.UUID(bytes=value)).upper() if value else None
    def day(value):
        return (datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc) + datetime.timedelta(seconds=value)).astimezone(zoneinfo.ZoneInfo(timezone)).date().isoformat()
    def columns(row, names):
        return {name: row['Z' + name.upper()] for name in names.split()}
    def add(table, key, fields, numbers, day_key=None, conversation=None):
        hashes = {}
        for name, value in fields.items():
            kind = 'null' if value is None else 'boolean' if isinstance(value, bool) else 'number' if isinstance(value, (int, float)) else 'string'
            text = '' if value is None else str(value).lower() if isinstance(value, bool) else str(value)
            # Diagnostic equality fingerprint, not encryption or a password hash.
            hashes[name] = hashlib.md5((kind + ':' + text).encode()).hexdigest()
        records.append(dict(table=table, key=key, day=day_key, conversation=conversation, hashes=hashes, numbers=numbers))
    for row in connection.execute('select * from ZDAILYENTRY'):
        add('journal_entries', row['ZDAYKEY'], columns(row, 'dayKey wakeUp studyHours workHours didRight learned forTomorrow journal didWrong bedtime rating archiveImportVersion'), columns(row, 'date updatedAt'), row['ZDAYKEY'])
    for row in connection.execute('select * from ZAIFINDING'):
        add('daily_findings', row['ZDAYKEY'], columns(row, 'health wealth mood time'), columns(row, 'date createdAt sourceUpdatedAt'), row['ZDAYKEY'])
    ids = set()
    for row in connection.execute('select * from ZVOICECONVERSATION where ZISJOURNALSESSION=1'):
        key = uid(row['ZID']); ids.add(key)
        fields = columns(row, 'state failure remoteID nextSequence recoveredUserWords'); fields['id'] = key
        fields.update({name: bool(row['Z' + name.upper()]) for name in ['closeConfirmed', 'applied', 'isJournalSession']})
        add('conversations', key, fields, columns(row, 'date startedAt endedAt durationSeconds'), day(row['ZDATE']))
    for row in connection.execute('select * from ZVOICETRANSCRIPTFRAGMENT'):
        parent = uid(row['ZCONVERSATIONID'])
        if parent not in ids: continue
        fields = columns(row, 'id sequence speaker text'); fields['conversationID'] = parent
        add('transcript_fragments', row['ZID'], fields, columns(row, 'startMS endMS receivedAt'), conversation=parent)
    for row in connection.execute('select * from ZVOICEJOURNALCONTRIBUTION'):
        parent = uid(row['ZCONVERSATIONID'])
        if parent not in ids: continue
        fields = dict(conversationID=parent, dayKey=row['ZDAYKEY'], sections=base64.b64encode(row['ZSECTIONS']).decode(), userWords=row['ZUSERWORDS'])
        add('journal_contributions', parent, fields, columns(row, 'createdAt'), row['ZDAYKEY'], parent)
    connection.close()
    return records

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('store', type=pathlib.Path)
    parser.add_argument('output', type=pathlib.Path)
    parser.add_argument('--timezone', required=True)
    args = parser.parse_args()
    records = manifest(args.store, args.timezone)
    args.output.write_text(json.dumps(records)); args.output.chmod(0o600)
    print(json.dumps(dict(records=len(records), fields=sum(len(row['hashes']) + len(row['numbers']) for row in records))))
