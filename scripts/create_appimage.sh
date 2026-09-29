#!/usr/bin/env bash
#
# Packages the Linux release bundle as an AppImage.
#
#   scripts/create_appimage.sh [SOURCE_DIR] [OUTPUT_DIR]
#
# Usually invoked through ./run_task.sh appimage, which builds the
# bundle first and then renames the result into build/outputs.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SOURCE_DIR="${1:-build/linux/x64/release/bundle}"
OUTPUT_DIR="${2:-build_appimage}"
APP_NAME="mytube"
APP_ID="com.mytube.app"

if [[ ! -d "$SOURCE_DIR" ]]; then
  echo "Error: $SOURCE_DIR not found. Run 'flutter build linux --release' first." >&2
  exit 1
fi

VERSION=$(grep '^version:' pubspec.yaml | head -n1 | awk '{print $2}' | cut -d'+' -f1)
ARCH=$(uname -m)

echo "--- PREPARING APPDIR ---"
APPDIR="$OUTPUT_DIR/AppDir"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" \
         "$APPDIR/usr/share/applications" \
         "$APPDIR/usr/share/icons/hicolor/512x512/apps"

cp -r "$SOURCE_DIR/." "$APPDIR/usr/bin/"
# libmpv and ffmpeg travel inside, so the target machine needs neither.
scripts/bundle_linux_libs.sh "$APPDIR/usr/bin"

cp "assets/$APP_ID.desktop" "$APPDIR/usr/share/applications/"
# appimagetool expects the desktop file and icon at the AppDir root too.
cp "assets/$APP_ID.desktop" "$APPDIR/"
cp "assets/app_icon_512.png" "$APPDIR/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"
cp "assets/app_icon_512.png" "$APPDIR/$APP_ID.png"
cp "assets/app_icon_512.png" "$APPDIR/.DirIcon"

# No LD_LIBRARY_PATH: the executable and every bundled library carry a
# RUNPATH to lib/, and an exported path would leak into the yt-dlp and
# ffmpeg children.
cat > "$APPDIR/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\${0}")")"
exec "\$HERE/usr/bin/$APP_NAME" "\$@"
EOF
chmod +x "$APPDIR/AppRun"

echo "--- RUNNING APPIMAGETOOL ---"
TOOL_PATH="$(command -v appimagetool || true)"
if [[ -z "$TOOL_PATH" ]]; then
  if [[ -x /tmp/appimagetool ]]; then
    TOOL_PATH=/tmp/appimagetool
  else
    echo "appimagetool not found; downloading to /tmp/appimagetool"
    curl -fL --retry 3 \
      https://github.com/AppImage/AppImageKit/releases/download/continuous/appimagetool-x86_64.AppImage \
      -o /tmp/appimagetool
    chmod +x /tmp/appimagetool
    TOOL_PATH=/tmp/appimagetool
  fi
fi

# APPIMAGE_EXTRACT_AND_RUN avoids needing FUSE, which containers and CI
# runners generally do not have.
ARCH="$ARCH" APPIMAGE_EXTRACT_AND_RUN=1 \
  "$TOOL_PATH" "$APPDIR" "$OUTPUT_DIR/MyTube-${VERSION}-${ARCH}.AppImage"

echo "Success: $OUTPUT_DIR/MyTube-${VERSION}-${ARCH}.AppImage"
