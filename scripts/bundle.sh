#!/bin/bash
# Builds a universal (Intel + Apple Silicon) VPNPortSync.app and zips it.
# Usage: scripts/bundle.sh [version]
set -euo pipefail

VERSION="${1:-0.0.0-dev}"
BUILD="${GITHUB_RUN_NUMBER:-1}"
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

APP="build/VPNPortSync.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/VPNPortSync" "$APP/Contents/MacOS/VPNPortSync"
sed -e "s/__VERSION__/${VERSION#v}/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

# Ad-hoc signature (no Apple Developer account): Gatekeeper asks once.
codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"
lipo -info "$APP/Contents/MacOS/VPNPortSync"

(cd build && ditto -c -k --keepParent VPNPortSync.app VPNPortSync.zip)
echo "Built build/VPNPortSync.zip ($VERSION)"
