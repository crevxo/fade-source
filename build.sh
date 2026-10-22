#!/bin/bash
# Builds Fade.app into ./build/ and (optionally) installs it to /Applications.
set -euo pipefail

cd "$(dirname "$0")"

APP="build/Fade.app"

echo "==> Compiling"
# The default build system (swiftbuild) stamps the binary as a macOS 15-SDK
# app, and macOS then draws it with the old, darker pre-glass look: square
# corners, square hover highlights. The native build system stamps the real
# SDK, so the popover gets the current dynamic glass.
BUILD_FLAGS=(-c release --arch arm64 --build-system native)
swift build "${BUILD_FLAGS[@]}"

# Asked for directly rather than hardcoded: SwiftPM has changed this path
# before (arm64-apple-macosx/release -> out/Products/Release) with no error,
# which left this script silently copying a stale binary from an old build.
BIN_PATH="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path 2>/dev/null)/Fade"
if [ ! -x "$BIN_PATH" ]; then
    echo "error: build succeeded but no binary at $BIN_PATH — refusing to ship a stale one" >&2
    exit 1
fi

echo "==> Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH" "$APP/Contents/MacOS/Fade"

SDK=$(otool -l "$BIN_PATH" | awk '/LC_BUILD_VERSION/{f=1} f&&/sdk/{print $2; exit}')
if [ "${SDK%%.*}" -lt 26 ]; then
    echo "error: binary is stamped with SDK $SDK; below 26 macOS draws the old darker look, not dynamic glass" >&2
    exit 1
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/Fade.icns "$APP/Contents/Resources/Fade.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Signing"
codesign --force --deep --sign - "$APP"

echo "==> Built $APP"
