#!/bin/bash
# Prints the release notes of a version, taken from CHANGELOG.md.
# Usage: scripts/release-notes.sh 0.6.0    (no argument: prints the latest version number)
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -eq 0 ]; then
  sed -n 's/^## \[\([0-9][0-9.]*\)\].*/\1/p' CHANGELOG.md | sed -n 1p
  exit
fi

NOTES="$(awk -v v="$1" '
  index($0, "## [" v "]") == 1 { found=1; next }
  found && /^## \[/ { exit }
  found { print }
' CHANGELOG.md)"
if [ -z "$NOTES" ]; then
  echo "No section for $1 in CHANGELOG.md" >&2
  exit 1
fi
cat <<EOF
$NOTES

### Install
Universal app (Intel and Apple Silicon), macOS 13 or later. Unzip and move **VPNPortSync** to Applications. The app is not notarized by Apple: open it once, then go to **System Settings > Privacy & Security** and click **Open Anyway** (or run \`xattr -dr com.apple.quarantine /Applications/VPNPortSync.app\`).
EOF
