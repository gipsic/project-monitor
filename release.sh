#!/bin/bash
# Builds a copy for other people: signs with Developer ID, notarizes and zips.
#   ./release.sh               sign only
#   ./release.sh --notarize    sign, then send to Apple. Needs:
#   APPLE_API_KEY      path of the App Store Connect API key (.p8)
#   APPLE_API_KEY_ID
#   APPLE_API_ISSUER
set -euo pipefail
cd "$(dirname "$0")"
IDENTITY="${IDENTITY:-Developer ID Application}"
APP="build/Project Monitor.app"
./build.sh
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
ZIP="build/ProjectMonitor-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
if [ "${1:-}" != "--notarize" ]; then echo "Signed, not notarized: $ZIP"; exit 0; fi
echo "Notarizing with key ${APPLE_API_KEY_ID:?}"
xcrun notarytool submit "$ZIP" \
  --key "${APPLE_API_KEY:?}" --key-id "${APPLE_API_KEY_ID:?}" --issuer "${APPLE_API_ISSUER:?}" --wait
xcrun stapler staple "$APP"
ditto -c -k --keepParent "$APP" "$ZIP"      # zip again, with the ticket inside
spctl --assess --type execute --verbose "$APP"
echo "Ready to share: $ZIP"
