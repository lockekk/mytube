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

# media_kit loads libmpv at runtime. It is not bundled here, so the
# AppImage still needs it present on the target machine.
if ! ldconfig -p 2>/dev/null | grep -q "libmpv.so"; then
  echo "WARNING: libmpv not found on this build host."
  echo "         Playback needs it at runtime: sudo apt install libmpv2"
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

cp "assets/$APP_ID.desktop" "$APPDIR/usr/share/applications/"
# appimagetool expects the desktop file and icon at the AppDir root too.
cp "assets/$APP_ID.desktop" "$APPDIR/"
cp "assets/app_icon_512.png" "$APPDIR/usr/share/icons/hicolor/512x512/apps/$APP_ID.png"
cp "assets/app_icon_512.png" "$APPDIR/$APP_ID.png"
cp "assets/app_icon_512.png" "$APPDIR/.DirIcon"

cat > "$APPDIR/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\${0}")")"
export LD_LIBRARY_PATH="\$HERE/usr/bin/lib:\$LD_LIBRARY_PATH"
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
