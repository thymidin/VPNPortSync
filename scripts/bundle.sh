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
cp -R Resources/*.lproj "$APP/Contents/Resources/"

# App icon: build AppIcon.icns from the 1024 px master.
ICONSET="build/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size*2)) $((size*2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/${VERSION#v}/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

# Ad-hoc signature (no Apple Developer account): Gatekeeper asks once.
codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"
lipo -info "$APP/Contents/MacOS/VPNPortSync"

# macOS only gives the Tahoe look to apps built with the macOS 26 SDK or later.
for arch in arm64 x86_64; do
  SDK="$(vtool -arch $arch -show-build "$APP/Contents/MacOS/VPNPortSync" | awk '$1 == "sdk" { print $2; exit }')"
  echo "$arch built with macOS SDK $SDK"
  if [ "${SDK%%.*}" -lt 26 ]; then
    echo "error: Xcode 26 or later is needed (SDK $SDK found)" >&2
    exit 1
  fi
done

(cd build && ditto -c -k --keepParent VPNPortSync.app VPNPortSync.zip)
(cd build && shasum -a 256 VPNPortSync.zip > VPNPortSync.zip.sha256 && cat VPNPortSync.zip.sha256)
echo "Built build/VPNPortSync.zip ($VERSION)"
