#!/usr/bin/env bash
set -euo pipefail

TEAM_ID="${TEAM_ID:?Set TEAM_ID=<YOUR_APPLE_TEAM_ID>}"
BUNDLE_ID="${BUNDLE_ID:-dev.igroza.AniShelf}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

mkdir -p dist/adhoc

echo "==> Generating Xcode project via XcodeGen..."
xcodegen generate

echo "==> Archiving Release build (Team: $TEAM_ID, Bundle ID: $BUNDLE_ID)..."
xcodebuild \
  -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath dist/AniShelf.xcarchive \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  archive

EXPORT_PLIST="$(mktemp -t ExportOptions-AdHoc.XXXXXX.plist)"
trap 'rm -f "$EXPORT_PLIST"' EXIT

cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>ad-hoc</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>compileBitcode</key>
  <false/>
</dict>
</plist>
EOF

echo "==> Exporting Ad-Hoc .ipa..."
xcodebuild \
  -exportArchive \
  -archivePath dist/AniShelf.xcarchive \
  -exportPath dist/adhoc \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -allowProvisioningUpdates

cp -f dist/adhoc/AniShelf.ipa dist/AniShelf-iOS-AdHoc.ipa
ls -lh dist/AniShelf-iOS-AdHoc.ipa
echo "==> Done: $ROOT_DIR/dist/AniShelf-iOS-AdHoc.ipa"
