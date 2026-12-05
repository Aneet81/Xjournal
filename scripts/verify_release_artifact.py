#!/usr/bin/env python3
"""Fail closed on unapproved resources. Never print resource contents or unknown filenames.
Checks an .app or the canonical app inside .xcarchive; no extraction, mutation or network access.
"""
import argparse
import hashlib
import os
import plistlib
import re
import stat
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
MACHO = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xce', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'}
SIGNATURES = {'CodeResources', 'CodeDirectory', 'CodeRequirements', 'CodeSignature'}
METADATA = {'Metadata.appintents/version.json', 'Metadata.appintents/extract.actionsdata'}
WEBRTC_MANIFEST = bytes.fromhex('eb9337f2dee5992f74ae2b10f78f526d3eec1da8cfde029131081c0b18579614')
RELEASE_ENDPOINT_KEYS = ('JournalAIGatewayURL', 'JournalWebRTCSetupURL', 'JournalTalkOrganizationURL', 'SUPABASE_URL')

class Rejected(Exception):
    pass

def require(ok):
    if not ok:
        raise Rejected('Release artifact rejected; inspect resource membership privately.')

def walk_error(error):
    name = Path(error.filename).name if error.filename else ''
    category = name if name in {'_CodeSignature', 'Metadata.appintents', 'swift-crypto_Crypto.bundle'} else 'resource-directory'
    raise Rejected(f"Unreadable {category} (scan errno {error.errno}).") from None

def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(65536), b''):
            value.update(block)
    return value.digest()

def hosted_https(value):
    if not isinstance(value, str) or not value.isascii() or '\\' in value or any(c.isspace() for c in value):
        return False
    try:
        url = urlsplit(value)
        host = url.hostname or ''
        labels = host.split('.')
        return (url.scheme == 'https' and url.port in (None, 443)
                and url.username is None and url.password is None
                and not url.query and not url.fragment
                and len(labels) >= 2 and labels[-1].isalpha()
                and all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label) for label in labels)
                and not (host == 'ts.net' or host.endswith(('.ts.net', '.local', '.localhost', '.home.arpa', '.internal', '.lan'))))
    except ValueError:
        return False

def validate_services(bundle, allow_responses_acceptance=False):
    """Distribution preflight, separate from the content/resource privacy scan."""
    bundle = Path(bundle)
    if bundle.suffix == '.xcarchive':
        bundle = bundle / 'Products/Applications/MirrorJournal.app'
    info = plistlib.loads((bundle / 'Info.plist').read_bytes())
    acceptance = info.get('JournalResponsesAcceptanceEnabled', 'NO')
    require(acceptance in ('NO', 'YES'))
    require(acceptance == 'NO' or allow_responses_acceptance)
    origin = info.get('SUPABASE_URL', '')
    require(hosted_https(origin))
    url = urlsplit(origin)
    require(url.hostname.endswith('.supabase.co') and not url.path.strip('/') and url.port is None)
    require(re.fullmatch(r'sb_publishable_[A-Za-z0-9_-]+', info.get('SUPABASE_PUBLISHABLE_KEY', '')) is not None)
    origin = origin.rstrip('/')
    require(info.get('JournalWebRTCSetupURL') == origin + '/functions/v1/gpt-live-webrtc')
    require(info.get('JournalTalkOrganizationURL') == origin + '/functions/v1/organize-talk')
    # Shared hosted calling is the release path; local relay compatibility is never a release setting.
    require(not info.get('JournalAIGatewayURL'))

def validate(bundle, guide, manifest=ROOT / "MirrorJournal/PrivacyInfo.xcprivacy"):
    bundle = Path(bundle)
    if bundle.suffix == '.xcarchive':
        require(bundle.is_dir() and not bundle.is_symlink())
        for name in ['Products', 'Applications']:
            bundle = bundle / name
            require(bundle.is_dir() and not bundle.is_symlink())
        bundle = bundle / 'MirrorJournal.app'
    require(bundle.suffix == '.app' and bundle.is_dir() and not bundle.is_symlink())
    require(guide.is_file() and not guide.is_symlink())
    require(manifest.is_file() and not manifest.is_symlink())
    count = 0
    def check_unit(folder, executable, identifier, kind):
        nonlocal count
        require(folder.is_dir() and not folder.is_symlink())
        info = folder / 'Info.plist'
        require(info.is_file() and not info.is_symlink())
        try:
            with info.open('rb') as stream:
                metadata = plistlib.load(stream)
            require(isinstance(metadata, dict))
            require(metadata.get('CFBundleIdentifier') == identifier and metadata.get('CFBundleExecutable') == executable)
            if kind == 'app':
                for key in RELEASE_ENDPOINT_KEYS:
                    value = metadata.get(key, '')
                    if value != '' and not hosted_https(value):
                        raise Rejected('Release endpoint must use hosted HTTPS.')
        except (ValueError, TypeError, plistlib.InvalidFileException):
            raise Rejected('Release metadata rejected.') from None
        saw_executable = False
        saw_guide = False
        saw_manifest = False
        saw_extension = False
        saw_privacy_bundle = False
        saw_frameworks = False
        for current, dirs, files in os.walk(folder, followlinks=False, onerror=walk_error):
            base = Path(current)
            # No directory may carry a symlink escape or an unreviewed bundle/plugin.
            for name in list(dirs):
                child = base / name
                require(not child.is_symlink())
                rel = child.relative_to(folder).as_posix()
                if kind == 'app' and rel == 'PlugIns/MirrorJournalLiveActivity.appex':
                    check_unit(child, 'MirrorJournalLiveActivity', 'com.aneet.mirrorjournal.liveactivity', 'extension')
                    saw_extension = True; dirs.remove(name)
                elif rel == 'swift-crypto_Crypto.bundle':
                    check_privacy_bundle(child); saw_privacy_bundle = True; dirs.remove(name)
                elif kind == 'app' and rel == 'Frameworks':
                    check_frameworks(child); saw_frameworks = True; dirs.remove(name)
                else:
                    require(rel in {'_CodeSignature', 'Metadata.appintents'} or (kind == 'app' and rel == 'PlugIns'))
            for name in files:
                path = base / name
                require(stat.S_ISREG(path.lstat().st_mode))
                rel = path.relative_to(folder).as_posix()
                count += 1
                if rel == executable:
                    with path.open('rb') as stream:
                        require(stream.read(4) in MACHO)
                    saw_executable = True
                elif kind == 'app' and rel == 'PrivacyInfo.xcprivacy':
                    require(digest(path) == digest(manifest)); saw_manifest = True
                elif kind == 'app' and rel == 'ConversationGuide.txt':
                    require(digest(path) == digest(guide)); saw_guide = True
                else:
                    require(rel in {'Info.plist', 'PkgInfo', 'embedded.mobileprovision'} | METADATA
                            or (rel.startswith('_CodeSignature/') and name in SIGNATURES))
        require(saw_executable)
        if kind == 'app':
            require(saw_guide and saw_manifest and saw_extension and saw_privacy_bundle and saw_frameworks)
    def check_frameworks(folder):
        nonlocal count
        framework = folder / 'WebRTC.framework'
        require(set(folder.iterdir()) == {framework} and framework.is_dir() and not framework.is_symlink())
        required = {'Info.plist', 'PrivacyInfo.xcprivacy', 'WebRTC'}
        require(required <= {path.name for path in framework.iterdir()})
        for current, dirs, files in os.walk(framework, followlinks=False, onerror=walk_error):
            base = Path(current)
            for name in dirs:
                path = base / name
                require(base == framework and name == '_CodeSignature' and not path.is_symlink())
            for name in files:
                path = base / name
                require(stat.S_ISREG(path.lstat().st_mode))
                if base == framework:
                    require(name in required)
                else:
                    require(base == framework / '_CodeSignature' and name in SIGNATURES)
                count += 1
        try:
            with (framework / 'Info.plist').open('rb') as stream:
                metadata = plistlib.load(stream)
            require(isinstance(metadata, dict) and metadata.get('CFBundleIdentifier') == 'org.webrtc.WebRTC'
                    and metadata.get('CFBundleExecutable') == 'WebRTC' and metadata.get('CFBundlePackageType') == 'FMWK')
        except (ValueError, TypeError, plistlib.InvalidFileException):
            raise Rejected('Release framework metadata rejected.') from None
        require(digest(framework / 'PrivacyInfo.xcprivacy') == WEBRTC_MANIFEST)
        with (framework / 'WebRTC').open('rb') as stream:
            require(stream.read(4) in MACHO)
    def check_privacy_bundle(folder):
        nonlocal count
        # Pinned swift-crypto resource bundle has only its manifest/platform signing metadata.
        require((folder / 'Info.plist').is_file() and (folder / 'PrivacyInfo.xcprivacy').is_file())
        for current, dirs, files in os.walk(folder, followlinks=False, onerror=walk_error):
            for name in dirs:
                child = Path(current) / name
                require(not child.is_symlink() and child.relative_to(folder).as_posix() == '_CodeSignature')
            for name in files:
                path = Path(current) / name
                require(stat.S_ISREG(path.lstat().st_mode))
                rel = path.relative_to(folder).as_posix()
                require(rel in {'Info.plist', 'PrivacyInfo.xcprivacy'}
                        or (rel.startswith('_CodeSignature/') and name in SIGNATURES))
                count += 1
    check_unit(bundle, 'MirrorJournal', 'com.aneet.mirrorjournal', 'app')
    return count

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, required=True)
    parser.add_argument('--require-services', action='store_true', help='Explicit distribution preflight (the default); does not prove deployment.')
    parser.add_argument('--privacy-only', action='store_true', help='Synthetic compile/resource check only; never certifies a distributable app.')
    parser.add_argument('--allow-responses-acceptance', action='store_true', help='Internal owner acceptance only; never certifies a public release.')
    parser.add_argument('--guide', type=Path, default=ROOT / 'MirrorJournal/Resources/ConversationGuide.txt')
    args = parser.parse_args()
    try:
        count = validate(args.bundle, args.guide)
        if not args.privacy_only or args.require_services: validate_services(args.bundle, args.allow_responses_acceptance)
    except Rejected as error:
        print("error: Release artifact privacy check failed. " + str(error))
        return 1
    except (OSError, ValueError):
        print('error: Release artifact privacy check failed. No file contents were printed; inspect the bundle privately.')
        return 1
    print(f'Release artifact privacy check passed ({count} approved files).')
    if not args.privacy_only or args.require_services: print('Shared hosted service configuration passed; live availability remains unverified.')
    else: print('Privacy-only check: service configuration and distribution are NOT verified.')
    if args.allow_responses_acceptance: print('Internal acceptance check only: public distribution is NOT approved.')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
