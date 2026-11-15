#!/usr/bin/env python3
"""Read only fixed-schema Journal Voice technical logs copied from the app's Diagnostics directory."""
import argparse
import datetime
import json
from pathlib import Path
import re
import uuid

EVENTS = set('voiceSendFailed voiceReceiveFailed voiceCommandRejected voiceRemoteClosed audioRouteObserved audioRouteChannels audioRouteChanged audioRouteRecovered audioRouteFailed startupContextPrepared startupContextSent startupContextAccepted startupContextFailed lookupReadCompleted lookupReadFailed lookupStarted lookupAppendAccepted lookupLoaded lookupDelivered lookupFailed lookupTimedOut contextAppendRejected playbackQueueEmpty playbackStarted playbackInterrupted journalCacheHit appOpened appActive appBackground talkTapped startBlocked sessionCreated startFailed voiceState captionSaved captionSaveFailed outboxSaveFailed endRequested captureClosed captureCloseSaved finalizationFailed organizationStarted organizationSaved organizationPartial organizationFailed hwmtStarted hwmtSaved hwmtFailed checkpointDispatch checkpointAccepted checkpointFailed checkpointReceiptPersisted checkpointReceiptSaveFailed backupPaused journalBackupStarted journalBackupCompleted journalBackupFailed contributionAccepted wakeTimeEditOpened sleepTimeEditOpened wakeTimeEditBlocked sleepTimeEditBlocked wakeTimeSaved sleepTimeSaved eventsDropped'.split())
STATES = set('idle connecting listening closing ended failed unknown'.split())
FAILURES = set('cancelled network timeout storage conflict permission validation audio paused operation'.split())
FIELDS = {'id','launchID','traceID','sessionID','at','event','state','failure','elapsedMS','count','revision','confirmed'}

def read(path):
    path = Path(path)
    if path.stat().st_size > 1_048_576:
        raise ValueError('Log exceeds the supported size. No content displayed.')
    archive = json.loads(path.read_bytes())
    if set(archive) != {'version','scope','records','dropped'} or archive['version'] != 1 or not re.fullmatch('[0-9a-f]{64}', archive['scope']):
        raise ValueError('Unknown diagnostic schema. No content displayed.')
    rows = archive['records']
    if not isinstance(rows, list) or len(rows) > 2000 or type(archive['dropped']) is not int or archive['dropped'] < 0:
        raise ValueError('Invalid diagnostic bounds.')
    for row in rows:
        if set(row)-FIELDS or not {'id','launchID','traceID','at','event'} <= set(row):
            raise ValueError('Unknown diagnostic fields. No content displayed.')
        for key in ['id','launchID','traceID','sessionID']:
            if row.get(key) is not None:
                uuid.UUID(row[key])
        if row['event'] not in EVENTS or row.get('state') not in STATES|{None} or row.get('failure') not in FAILURES|{None}:
            raise ValueError('Unknown diagnostic labels. No content displayed.')
        if type(row['at']) not in (int,float) or not -1e11 < row['at'] < 1e11:
            raise ValueError('Invalid diagnostic timestamp.')
        for key in ['elapsedMS','count','revision']:
            if row.get(key) is not None and (type(row[key]) is not int or not 0 <= row[key] <= 2**63-1):
                raise ValueError('Invalid diagnostic counter.')
        if row.get('confirmed') is not None and type(row['confirmed']) is not bool:
            raise ValueError('Invalid diagnostic confirmation.')
    return archive

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file', type=Path, help='A single scope-<hash>.json copied privately from Diagnostics')
    parser.add_argument('--session', type=uuid.UUID)
    parser.add_argument('--limit', type=int, default=100)
    args = parser.parse_args()
    if not 1 <= args.limit <= 2000:
        parser.error('--limit must be 1..2000')
    try:
        archive = read(args.file)
        rows = [r for r in archive['records'] if args.session is None or (r.get('sessionID') or '').lower() == str(args.session)]
        print(f"Retained {len(archive['records'])}; dropped/unconfirmed {archive['dropped']}. Technical metadata only; gaps do not establish app success/failure.")
        for row in rows[-args.limit:]:
            at = datetime.datetime.fromtimestamp(row['at'] + 978307200, datetime.timezone.utc).isoformat()
            parts = [at, row['event'], f"trace={row['traceID']}"]
            for key in ['sessionID','state','failure','elapsedMS','count','revision','confirmed']:
                if row.get(key) is not None:
                    parts.append(f'{key}={row[key]}')
            print(' '.join(parts))
    except (ValueError, TypeError, KeyError, OSError, OverflowError):
        parser.exit(1, 'Technical log unavailable or schema validation failed. No content displayed.\n')
if __name__ == '__main__':
    main()
