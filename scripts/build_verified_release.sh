#!/bin/sh
# Canonical offline Simulator Release build. Scan only after metadata/signing finish.
# Device archives and exported apps also require verify_release_artifact.py separately.
set -eu
cd "$(dirname "$0")/.."
xcodebuild build -project MirrorJournal.xcodeproj -scheme MirrorJournal \
  -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath work/SessionSavingDerivedData \
  -skipPackageUpdates -disableAutomaticPackageResolution
bundle=work/SessionSavingDerivedData/Build/Products/Release-iphonesimulator/MirrorJournal.app
PYTHONDONTWRITEBYTECODE=1 python3 scripts/verify_release_artifact.py --bundle "$bundle"
/usr/bin/codesign --verify --deep --strict "$bundle"
