#!/usr/bin/env bash
#
# Packages the macOS release app as a .dmg.
#
#   scripts/create_dmg.sh [SOURCE_APP] [OUTPUT_DIR]
#
# Usually invoked through ./run_task.sh macos-build, which builds the
# app first and then renames the result into build/outputs.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SOURCE_APP="${1:-build/macos/Build/Products/Release/MyTube.app}"
OUTPUT_DIR="${2:-build_dmg}"

if [[ ! -d "$SOURCE_APP" ]]; then
  echo "Error: $SOURCE_APP not found. Run 'flutter build macos --release' first." >&2
  exit 1
fi
command -v hdiutil >/dev/null || {
  echo "Error: hdiutil not found. This script only runs on macOS." >&2
  exit 1
}

VERSION=$(grep '^version:' pubspec.yaml | head -n1 | awk '{print $2}' | cut -d'+' -f1)
ARCH=arm64
DMG_PATH="$OUTPUT_DIR/MyTube-${VERSION}-${ARCH}.dmg"

echo "--- PREPARING DMG STAGING ---"
STAGING="$OUTPUT_DIR/staging"
rm -rf "$STAGING"
mkdir -p "$STAGING"

# ditto, not cp: media_kit ships .framework bundles whose Versions/Current
# are symlinks, and the app is ad-hoc signed, so the copy has to preserve
# symlinks and extended attributes or the signature no longer validates.
ditto "$SOURCE_APP" "$STAGING/$(basename "$SOURCE_APP")"

# The whole point of shipping a .dmg rather than an archive: it gives the
# drag-to-Applications gesture. An app left running from Downloads stays
# quarantined and gets path-translocated to a read-only mount; moving it
# to /Applications ends the translocation. The quarantine itself stays
# until the user clears it -- the README and release notes say how.
ln -s /Applications "$STAGING/Applications"

echo "--- BUILDING DMG ---"
mkdir -p "$OUTPUT_DIR"
rm -f "$DMG_PATH"
# HFS+ rather than the APFS default: readable by every macOS that can run
# an arm64 build, and smaller for an image this size.
hdiutil create \
  -volname "MyTube $VERSION" \
  -srcfolder "$STAGING" \
  -fs HFS+ \
  -format UDZO \
  -quiet \
  "$DMG_PATH"

rm -rf "$STAGING"

# Not signed or notarised - there is no Developer ID cert configured, so
# Gatekeeper still needs a manual override on the receiving machine.
echo "Success: $DMG_PATH"
