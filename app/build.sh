#!/bin/bash
# Compile et assemble capture-pro.app dans app/build/
set -e
cd "$(dirname "$0")"
CONFIG=${1:-release}
swift build -c "$CONFIG"
BIN=".build/$CONFIG/CapturePro"
APP="build/capture-pro.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CapturePro"
cp Resources/Info.plist "$APP/Contents/Info.plist"
rm -rf "$APP/Contents/Resources/chrome-extension"; cp -R ../chrome-extension "$APP/Contents/Resources/chrome-extension"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
ID=$(security find-identity -v -p codesigning | grep -m1 "Apple Development" | awk '{print $2}')
if [ -n "$ID" ]; then
  codesign --force --options runtime --entitlements Resources/CapturePro.entitlements --sign "$ID" "$APP"
else
  codesign --force --entitlements Resources/CapturePro.entitlements --sign - "$APP"
fi
echo "OK : $APP"
