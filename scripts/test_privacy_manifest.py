"""Offline contract checks for the reviewed app manifest, not Apple's upload validator."""
import plistlib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

class AppPrivacyManifestTests(unittest.TestCase):
    def setUp(self):
        self.manifest = plistlib.loads((ROOT / 'MirrorJournal/PrivacyInfo.xcprivacy').read_bytes())

    def testCurrentRequiredReasonsAreExactAndUnique(self):
        entries = self.manifest['NSPrivacyAccessedAPITypes']
        actual = {e['NSPrivacyAccessedAPIType']: e['NSPrivacyAccessedAPITypeReasons'] for e in entries}
        self.assertEqual(len(actual), len(entries))
        self.assertEqual(actual, {
            'NSPrivacyAccessedAPICategoryUserDefaults': ['CA92.1'],
            'NSPrivacyAccessedAPICategorySystemBootTime': ['35F9.1'],
            'NSPrivacyAccessedAPICategoryFileTimestamp': ['C617.1'],
        })

    def testNoTrackingAndNoAdvertisingDeclarations(self):
        self.assertIs(self.manifest['NSPrivacyTracking'], False)
        self.assertEqual(self.manifest['NSPrivacyTrackingDomains'], [])
        for entry in self.manifest['NSPrivacyCollectedDataTypes']:
            self.assertIs(entry['NSPrivacyCollectedDataTypeTracking'], False)
            self.assertIs(entry['NSPrivacyCollectedDataTypeLinked'], True)
            self.assertIn('NSPrivacyCollectedDataTypePurposeAppFunctionality', entry['NSPrivacyCollectedDataTypePurposes'])
            self.assertLessEqual(set(entry['NSPrivacyCollectedDataTypePurposes']), {
                'NSPrivacyCollectedDataTypePurposeAppFunctionality',
                'NSPrivacyCollectedDataTypePurposeProductPersonalization',
            })

    def testCollectedTypesMatchReviewedAppFlows(self):
        entries = self.manifest['NSPrivacyCollectedDataTypes']
        actual = {e['NSPrivacyCollectedDataType'] for e in entries}
        self.assertEqual(len(actual), len(entries))
        self.assertEqual(actual, {'NSPrivacyCollectedDataType' + suffix for suffix in (
            'EmailAddress', 'UserID', 'OtherUserContent', 'Health', 'Fitness')})

if __name__ == '__main__': unittest.main()
