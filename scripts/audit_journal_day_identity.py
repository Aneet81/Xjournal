#!/usr/bin/env python3
"""Read-only, metadata-only audit of a private SwiftData snapshot's civil-day evidence.

Never reads journal text, transcript text, recordings or credentials. Reports aggregate
counts and an equality fingerprint; does not establish pins or modify the store.
"""
import argparse
import collections
from contextlib import closing
import datetime
import hashlib
import json
import pathlib
import sqlite3
import uuid


def valid_day(value):
    if not isinstance(value, str) or len(value) != 10 or not value.isascii():
        return False
    try:
        return datetime.date.fromisoformat(value).isoformat() == value
    except ValueError:
        return False


def audit(store):
    uri = pathlib.Path(store).resolve().as_uri() + '?mode=ro'
    with closing(sqlite3.connect(uri, uri=True)) as connection:
        connection.execute('pragma query_only=on')
        if connection.execute('pragma quick_check').fetchone()[0] != 'ok':
            raise ValueError('Snapshot integrity check failed; nothing changed')
        columns = {row[1] for row in connection.execute('pragma table_info(ZVOICECONVERSATION)')}
        pin = 'ZJOURNALDAYKEY' if 'ZJOURNALDAYKEY' in columns else 'NULL'
        conversations = connection.execute(
            'select ZID,ZDATE,' + pin + ' from ZVOICECONVERSATION where ZISJOURNALSESSION=1'
        ).fetchall()
        counts = collections.Counter()
        resolved = []
        for identifier, date, pinned in conversations:
            receipts = {row[0] for row in connection.execute(
                'select ZDAYKEY from ZVOICEJOURNALCONTRIBUTION where ZCONVERSATIONID=?', (identifier,)
            )}
            keys = receipts | ({pinned} if pinned is not None else set())
            source = 'pin_or_receipt'
            if not keys:
                keys = {row[0] for row in connection.execute(
                    'select ZDAYKEY from ZDAILYENTRY where ZDATE=?', (date,)
                )}
                source = 'unique_exact_entry_date'
            if any(not valid_day(key) for key in keys):
                counts['invalid'] += 1
            elif len(keys) != 1:
                counts['conflicting' if keys else 'missing'] += 1
            else:
                counts[source] += 1
                resolved.append(str(uuid.UUID(bytes=identifier)).upper() + ':' + next(iter(keys)))
        return {
            'snapshot_only': True,
            'real_conversations': len(conversations),
            'excluded_non_journal': connection.execute(
                'select count(*) from ZVOICECONVERSATION where ZISJOURNALSESSION is not 1'
            ).fetchone()[0],
            'evidence_counts': dict(sorted(counts.items())),
            'resolved': len(resolved),
            'held': len(conversations) - len(resolved),
            # Equality diagnostic only, not encryption; matches the documented aggregate SQL check.
            'id_day_fingerprint': hashlib.md5('|'.join(sorted(resolved)).encode()).hexdigest(),
        }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('snapshot', type=pathlib.Path)
    print(json.dumps(audit(parser.parse_args().snapshot), sort_keys=True))
