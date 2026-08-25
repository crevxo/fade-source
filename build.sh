#!/bin/bash
# Builds Fade.app into ./build/ and (optionally) installs it to /Applications.
set -euo pipefail

cd "$(dirname "$0")"

APP="build/Fade.app"

echo "==> Compiling"
swift build -c release --arch arm64

echo "==> Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/arm64-apple-macosx/release/Fade "$APP/Contents/MacOS/Fade"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/Fade.icns "$APP/Contents/Resources/Fade.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Signing"
codesign --force --deep --sign - "$APP"

echo "==> Built $APP"
