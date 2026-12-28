#!/bin/bash
# Builds "build/Project Monitor.app" for arm64 and signs it for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Project Monitor.app"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library \
  Sources/*.swift -o "$APP/Contents/MacOS/ProjectMonitor"
codesign --force --sign - "$APP"
echo "OK: $APP"
