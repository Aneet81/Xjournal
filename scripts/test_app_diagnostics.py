import json
import tempfile
import unittest
from pathlib import Path
from read_app_diagnostics import read

class DiagnosticsReaderTests(unittest.TestCase):
    def fixture(self):
        return {'version':1,'scope':'a'*64,'records':[{'id':'11111111-1111-4111-8111-111111111111','launchID':'22222222-2222-4222-8222-222222222222','traceID':'33333333-3333-4333-8333-333333333333','at':800000000,'event':'talkTapped'}],'dropped':0}
    def parse(self,value):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'scope.json';path.write_text(json.dumps(value));return read(path)
    def test_valid_metadata(self):
        self.assertEqual(self.parse(self.fixture())['records'][0]['event'],'talkTapped')
    def test_time_edit_events_are_fixed_metadata_only(self):
        for event in ["voiceSendFailed","voiceReceiveFailed","voiceCommandRejected","voiceRemoteClosed","audioRouteObserved","audioRouteChannels","audioRouteChanged","audioRouteRecovered","audioRouteFailed","startupContextPrepared","startupContextSent","startupContextAccepted","startupContextFailed","lookupStarted","lookupLoaded","lookupDelivered","lookupFailed","lookupTimedOut","lookupAppendAccepted","lookupReadCompleted","lookupReadFailed","contextAppendRejected","playbackStarted","playbackInterrupted","playbackQueueEmpty","journalCacheHit","wakeTimeEditOpened","sleepTimeEditBlocked","wakeTimeSaved","sleepTimeSaved"]:
            row=self.fixture();row["records"][0]["event"]=event
            self.assertEqual(self.parse(row)["records"][0]["event"],event)
    def test_unknown_fields_and_labels_fail_closed(self):
        for field,value in [('transcript','PRIVATE'),('event','PRIVATE'),('failure','https://secret.invalid')]:
            row=self.fixture();row['records'][0][field]=value
            with self.assertRaises(ValueError):self.parse(row)
    def test_invalid_ids_and_bounds(self):
        row=self.fixture();row['records'][0]['traceID']='sk-secret'
        with self.assertRaises(ValueError):self.parse(row)
        row=self.fixture();row['records']*=2001
        with self.assertRaises(ValueError):self.parse(row)
if __name__=='__main__':unittest.main()
