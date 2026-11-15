#!/usr/bin/env python3
"""Fail closed on unapproved resources. Never print resource contents or unknown filenames.
Checks an .app or the canonical app inside .xcarchive; no extraction, mutation or network access.
"""
import argparse
import hashlib
import os
import plistlib
import stat
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MACHO = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xce', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'}
SIGNATURES = {'CodeResources', 'CodeDirectory', 'CodeRequirements', 'CodeSignature'}
METADATA = {'Metadata.appintents/version.json', 'Metadata.appintents/extract.actionsdata'}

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
        except (ValueError, TypeError, plistlib.InvalidFileException):
            raise Rejected('Release metadata rejected.') from None
        saw_executable = False
        saw_guide = False
        saw_manifest = False
        saw_extension = False
        saw_privacy_bundle = False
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
            require(saw_guide and saw_manifest and saw_extension and saw_privacy_bundle)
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
    parser.add_argument('--guide', type=Path, default=ROOT / 'MirrorJournal/Resources/ConversationGuide.txt')
    args = parser.parse_args()
    try:
        count = validate(args.bundle, args.guide)
    except Rejected as error:
        print("error: Release artifact privacy check failed. " + str(error))
        return 1
    except (OSError, ValueError):
        print('error: Release artifact privacy check failed. No file contents were printed; inspect the bundle privately.')
        return 1
    print(f'Release artifact privacy check passed ({count} approved files).')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
