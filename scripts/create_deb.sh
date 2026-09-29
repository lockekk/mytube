#!/usr/bin/env bash
#
# Packages the Linux release bundle as a .deb.
#
#   scripts/create_deb.sh [SOURCE_DIR] [OUTPUT_DIR]
#
# Usually invoked through ./run_task.sh deb.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SOURCE_DIR="${1:-build/linux/x64/release/bundle}"
OUTPUT_DIR="${2:-build_deb}"
APP_NAME="mytube"
APP_ID="com.mytube.app"

if [[ ! -d "$SOURCE_DIR" ]]; then
  echo "Error: $SOURCE_DIR not found. Run 'flutter build linux --release' first." >&2
  exit 1
fi
command -v dpkg-deb >/dev/null || {
  echo "Error: dpkg-deb not found. Install it: sudo apt install dpkg-dev" >&2
  exit 1
}

VERSION=$(grep '^version:' pubspec.yaml | head -n1 | awk '{print $2}' | cut -d'+' -f1)
ARCH=$(dpkg --print-architecture)
PACKAGE_NAME="${APP_NAME}_${VERSION}_${ARCH}"
DEB_DIR="$OUTPUT_DIR/$PACKAGE_NAME"

echo "--- PREPARING DEB STRUCTURE ---"
rm -rf "$DEB_DIR"
mkdir -p "$DEB_DIR/opt/$APP_ID" \
         "$DEB_DIR/usr/bin" \
         "$DEB_DIR/usr/share/applications" \
         "$DEB_DIR/usr/share/icons/hicolor/512x512/apps" \
         "$DEB_DIR/DEBIAN"

cp -r "$SOURCE_DIR/." "$DEB_DIR/opt/$APP_ID/"
# libmpv and ffmpeg travel inside, as in the AppImage: one tested set of
# libraries rather than whatever version the target release carries.
scripts/bundle_linux_libs.sh "$DEB_DIR/opt/$APP_ID"
ln -s "/opt/$APP_ID/$APP_NAME" "$DEB_DIR/usr/bin/$APP_NAME"
cp "assets/$APP_ID.desktop" "$DEB_DIR/usr/share/applications/"
cp "assets/app_icon_512.png" "$DEB_DIR/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"

# libmpv and ffmpeg are bundled, so what is left is what the bundle
# deliberately leaves to the system: the GTK the Flutter shell runs on,
# ALSA, which has to match the host's sound setup, and the GLES library
# the Flutter engine opens at startup and aborts without. GTK and ALSA
# were renamed with a t64 suffix in the 64-bit time_t transition. yt-dlp
# is only Recommends -- distro copies go stale fast, and the app can
# fetch its own newer one from Settings.
cat > "$DEB_DIR/DEBIAN/control" <<EOF
Package: $APP_NAME
Version: $VERSION
Section: video
Priority: optional
Architecture: $ARCH
Depends: libgtk-3-0t64 | libgtk-3-0, libasound2t64 | libasound2, libgles2
Recommends: yt-dlp
Maintainer: MyTube
Description: Share-to-queue video downloader and offline player
 Queue videos shared from other apps, download them with yt-dlp, and
 play them back offline with a sleep timer and screen-off audio.
EOF

# Normalise modes to 755 dirs / 644 files. mkdir inherits the build
# user's umask, which leaves group-writable system directories in the
# package. Capital X keeps the +x already on the app binary.
chmod -R u=rwX,go=rX "$DEB_DIR"

echo "--- BUILDING DEB PACKAGE ---"
# --root-owner-group records files as root:root regardless of the
# unprivileged build user; without it newer dpkg warns about the owner.
dpkg-deb --root-owner-group --build "$DEB_DIR"
echo "Success: $DEB_DIR.deb"
