import importlib.util
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('release_check', Path(__file__).with_name('verify_release_artifact.py'))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

class ReleaseArtifactTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='release-synthetic-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.app = self.root / 'MirrorJournal.app'; self.app.mkdir()
        self.guide = self.root / 'approved-guide.txt'; self.guide.write_text('Synthetic approved guide.')
        (self.app / 'ConversationGuide.txt').write_bytes(self.guide.read_bytes())
        (self.app / 'PrivacyInfo.xcprivacy').write_bytes((m.ROOT / 'MirrorJournal/PrivacyInfo.xcprivacy').read_bytes())
        self.unit(self.app, 'MirrorJournal', 'com.aneet.mirrorjournal')
        self.ext = self.app / 'PlugIns/MirrorJournalLiveActivity.appex'; self.ext.mkdir(parents=True)
        self.unit(self.ext, 'MirrorJournalLiveActivity', 'com.aneet.mirrorjournal.liveactivity')
        sdk = self.app / 'swift-crypto_Crypto.bundle'; sdk.mkdir(exist_ok=True)
        (sdk / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleName':'SyntheticCrypto'}))
        (sdk / 'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({'NSPrivacyTracking':False}))
        self.framework = self.app / 'Frameworks/WebRTC.framework'
        self.framework.mkdir(parents=True)
        self.unit(self.framework, 'WebRTC', 'org.webrtc.WebRTC', CFBundlePackageType='FMWK')
        self.framework_manifest = self.framework / 'PrivacyInfo.xcprivacy'
        self.framework_manifest.write_bytes(plistlib.dumps({'NSPrivacyTracking': False}))
        pin = patch.object(m, 'WEBRTC_MANIFEST', m.digest(self.framework_manifest))
        pin.start()
        self.addCleanup(pin.stop)
    def unit(self, folder, executable, identifier, **metadata):
        (folder / executable).write_bytes(b'\xcf\xfa\xed\xfeSYNTHETIC_EXECUTABLE')
        (folder / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':identifier,'CFBundleExecutable':executable, **metadata}))
    def testOnlyPinnedFrameworkFilesAndSigningMetadataAllowed(self):
        signature = self.framework / '_CodeSignature'
        signature.mkdir()
        (signature / 'CodeResources').write_text('Synthetic signature')
        self.assertGreater(m.validate(self.app, self.guide), 0)
        for base in (self.framework.parent, self.framework, signature):
            with self.subTest(base=base.name):
                fixture = base / 'unexpected.data'
                fixture.write_text('SYNTHETIC_PRIVATE_SENTINEL')
                with self.assertRaises(m.Rejected) as caught: m.validate(self.app, self.guide)
                self.assertNotIn(fixture.name, str(caught.exception))
                fixture.unlink()
        (self.framework / 'PrivacyInfo.xcprivacy').unlink()
        self.framework_manifest.symlink_to(self.app / 'PrivacyInfo.xcprivacy')
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testChangedFrameworkManifestAndMissingFrameworkRejected(self):
        self.framework_manifest.write_bytes(b'SYNTHETIC_PRIVATE_SENTINEL')
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
        self.framework.parent.rename(self.root / 'moved-frameworks')
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testReleaseEndpointConfigurationRejectsLocalAndTailnetURLs(self):
        info = self.app / 'Info.plist'
        metadata = plistlib.loads(info.read_bytes())
        for key in m.RELEASE_ENDPOINT_KEYS:
            for value in ('https://developer-mac.example.ts.net', 'https://mac.local', 'https://localhost',
                          'https://127.0.0.1', 'https://192.168.1.2', 'https://[::1]', 'http://api.example.com'):
                with self.subTest(key=key, value=value):
                    info.write_bytes(plistlib.dumps({**metadata, key: value}))
                    with self.assertRaises(m.Rejected) as caught: m.validate(self.app, self.guide)
                    self.assertNotIn(value, str(caught.exception))
        info.write_bytes(plistlib.dumps({**metadata, 'JournalAIGatewayURL': 'https://api.example.com'}))
        self.assertGreater(m.validate(self.app, self.guide), 0)
    def testDistributionRequiresOneCanonicalHostedConfiguration(self):
        info = self.app / 'Info.plist'
        original = plistlib.loads(info.read_bytes())
        with self.assertRaises(m.Rejected): m.validate_services(self.app)
        origin = 'https://shared-fixture.supabase.co'
        configured = {**original, 'SUPABASE_URL': origin, 'SUPABASE_PUBLISHABLE_KEY': 'sb_publishable_synthetic',
            'JournalWebRTCSetupURL': origin + '/functions/v1/gpt-live-webrtc',
            'JournalTalkOrganizationURL': origin + '/functions/v1/organize-talk'}
        info.write_bytes(plistlib.dumps(configured)); m.validate_services(self.app)
        info.write_bytes(plistlib.dumps({**configured, 'JournalResponsesAcceptanceEnabled': 'YES'}))
        with self.assertRaises(m.Rejected): m.validate_services(self.app)
        m.validate_services(self.app, allow_responses_acceptance=True)
        for invalid in (True, 'yes', '', '$(UNEXPANDED)'):
            info.write_bytes(plistlib.dumps({**configured, 'JournalResponsesAcceptanceEnabled': invalid}))
            with self.assertRaises(m.Rejected): m.validate_services(self.app, allow_responses_acceptance=True)
        for key, value in [('SUPABASE_PUBLISHABLE_KEY', 'sk-synthetic-secret'),
                           ('JournalAIGatewayURL', 'https://developer.example.ts.net'),
                           ('JournalWebRTCSetupURL', 'https://other.supabase.co/functions/v1/gpt-live-webrtc'),
                           ('JournalTalkOrganizationURL', ''), ('SUPABASE_URL', '')]:
            info.write_bytes(plistlib.dumps({**configured, key: value}))
            with self.assertRaises(m.Rejected): m.validate_services(self.app)

    def testApprovedAppGuideExtensionAndMetadata(self):
        (self.app / 'Metadata.appintents').mkdir()
        (self.app / 'Metadata.appintents/version.json').write_text('{}')
        sdk = self.app / 'swift-crypto_Crypto.bundle'; sdk.mkdir(exist_ok=True)
        (sdk / 'PrivacyInfo.xcprivacy').write_text('Synthetic manifest')
        self.assertGreater(m.validate(self.app, self.guide), 5)
    def testAllUnapprovedRawNamesRejectedWithoutReadingOrReportingContents(self):
        for name in ['JournalEntries2025.json', 'captions.jsonl', 'backup.sqlite', 'audio.caf', 'innocent.txt', 'fixture.plist', '.env', 'renamed.data']:
            with self.subTest(name=name):
                path = self.app / name; path.write_text('SYNTHETIC_PRIVATE_SENTINEL')
                with self.assertRaises(m.Rejected) as caught: m.validate(self.app, self.guide)
                self.assertNotIn('SYNTHETIC_PRIVATE_SENTINEL', str(caught.exception)); path.unlink()
    def testNestedPluginAndSDKFixtureRejected(self):
        for base in [self.ext, self.app / 'swift-crypto_Crypto.bundle']:
            base.mkdir(exist_ok=True)
            path = base / 'fixture.json'; path.write_text('synthetic')
            with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
            path.unlink()
    def testTestBundlesAndUnknownDirectoriesRejected(self):
        (self.app / 'PlugIns/PrivateTests.xctest').mkdir()
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testSymlinksAndNonExecutableDataRejected(self):
        path = self.app / 'leak'; path.symlink_to(self.guide)
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
        path.unlink()
        outside = self.root / 'outside'; outside.mkdir()
        link = self.app / 'directory-link'; link.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
        link.unlink(); (self.app / 'MirrorJournal').write_text('synthetic text disguised as executable')
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testMissingExecutablesAndMalformedMetadataRejected(self):
        for folder, name in [(self.app, 'MirrorJournal'), (self.ext, 'MirrorJournalLiveActivity')]:
            path = folder / name; data = path.read_bytes(); path.unlink()
            with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
            path.write_bytes(data)
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(['SYNTHETIC_PRIVATE_SENTINEL']))
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testUnreadableApprovedDirectoriesFailClosed(self):
        for directory in [self.app / 'Metadata.appintents', self.app / 'swift-crypto_Crypto.bundle/_CodeSignature']:
            directory.mkdir()
            (directory / 'unapproved.synthetic').write_text('Synthetic only')
            directory.chmod(0)
            try:
                if __import__('os').geteuid() == 0:
                    # Root can enumerate chmod000. Exercise the same actual error callback deterministically.
                    with self.assertRaises(m.Rejected): m.walk_error(PermissionError())
                else:
                    with self.assertRaises(m.Rejected) as caught: m.validate(self.app, self.guide)
                    self.assertTrue(str(caught.exception).startswith("Unreadable "))
            finally:
                directory.chmod(0o700)
                (directory / "unapproved.synthetic").unlink(); directory.rmdir()
    def testMissingPinnedPrivacyManifestRejected(self):
        (self.app / 'swift-crypto_Crypto.bundle/PrivacyInfo.xcprivacy').unlink()
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testMissingOrChangedGuideRejected(self):
        path = self.app / 'ConversationGuide.txt'; path.write_text('Changed synthetic text')
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
        path.unlink()
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
    def testMissingOrChangedAppManifestRejected(self):
        path = self.app / 'PrivacyInfo.xcprivacy'; original = path.read_bytes()
        path.write_bytes(plistlib.dumps({'NSPrivacyTracking': True}))
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
        path.unlink()
        with self.assertRaises(m.Rejected): m.validate(self.app, self.guide)
        path.write_bytes(original)
        self.assertGreater(m.validate(self.app, self.guide), 0)

    def testArchiveEntryPointAndRequiredExtension(self):
        archive = self.root / 'Synthetic.xcarchive'; target = archive / 'Products/Applications'; target.mkdir(parents=True)
        self.app.rename(target / self.app.name)
        self.assertGreater(m.validate(archive, self.guide), 0)
        (target / self.app.name / 'PlugIns/MirrorJournalLiveActivity.appex/Info.plist').unlink()
        with self.assertRaises(m.Rejected): m.validate(archive, self.guide)

if __name__ == '__main__': unittest.main()
