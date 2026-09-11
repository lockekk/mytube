#!/usr/bin/env bash
#
# MyTube task runner.  ./run_task.sh [task]   (no task = menu)
#
# Builds are --release on purpose: the yt-dlp bridge, playback and the
# background service all behave differently under a debug engine.
#
# Finished artifacts are renamed and collected into build/outputs, so
# what lands there is ready to attach to a GitHub release as-is.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

OUTPUT_DIR="build/outputs"
VERSION=$(grep '^version:' pubspec.yaml | head -n1 | awk '{print $2}' | cut -d'+' -f1)

# Android and macOS are arm64-only, Linux is x64; every finalize call
# passes its arch explicitly, so there is nothing to detect here.
# finalize <source> <os-tag> <ext> [arch]  ->  build/outputs/MyTube_<ver>_<os>_<arch>.<ext>
finalize() {
  local source="$1" os_tag="$2" ext="$3" arch="$4"
  local name="MyTube_${VERSION}_${os_tag}_${arch}.${ext}"
  if [[ ! -e "$source" ]]; then
    echo "Error: artifact not found: $source" >&2
    return 1
  fi
  mkdir -p "$OUTPUT_DIR"
  rm -rf "${OUTPUT_DIR:?}/$name"
  mv "$source" "$OUTPUT_DIR/$name"
  echo "Artifact finalized: $OUTPUT_DIR/$name ($(du -sh "$OUTPUT_DIR/$name" | awk '{print $1}'))"
}

# Menu order. Each entry is "task:description"; the number shown is just
# the position here, so adding a task needs no other edit.
TASKS=(
  "linux:run on Linux"
  "macos:run on macOS"
  "android:run on a connected Android device"
  "apk:build the release APK (arm64)"
  "linux-build:build the Linux bundle as a tarball"
  "appimage:build a Linux AppImage"
  "deb:build a Linux .deb package"
  "macos-build:build the macOS app as a zip"
  "keystore:create the release signing key (once, before the first release)"
  "install:adb install the APK from build/outputs"
  "logs:tail this app's device logs"
  "analyze:flutter analyze --fatal-infos"
  "test:flutter test"
  "clean:flutter clean, then pub get"
)

usage() {
  echo "Tasks:"
  local i=1
  for entry in "${TASKS[@]}"; do
    printf '  %2d) %-12s %s\n' "$i" "${entry%%:*}" "${entry#*:}"
    i=$((i + 1))
  done
}

case "${1:-menu}" in
  linux)   flutter run -d linux --release ;;
  macos)   flutter run -d macos --release ;;
  android) flutter run --release --target-platform android-arm64 ;;

  apk)
    # arm64 only: the bundled Python, ffmpeg and libmpv runtimes are
    # per-ABI, so building all three would triple the APK for hardware
    # this app never runs on. (Set here, not in Gradle — the Flutter
    # Gradle plugin overwrites abiFilters from --target-platform.)
    flutter build apk --release --target-platform android-arm64
    finalize build/app/outputs/flutter-apk/app-release.apk android apk arm64
    ;;

  linux-build)
    flutter build linux --release
    tar -czf build/linux-bundle.tar.gz -C build/linux/x64/release/bundle .
    finalize build/linux-bundle.tar.gz linux tar.gz x64
    ;;

  appimage)
    flutter build linux --release
    scripts/create_appimage.sh
    finalize "build_appimage/MyTube-${VERSION}-$(uname -m).AppImage" linux AppImage x64
    ;;

  deb)
    flutter build linux --release
    scripts/create_deb.sh
    finalize "build_deb/mytube_${VERSION}_$(dpkg --print-architecture).deb" linux deb x64
    ;;

  macos-build)
    flutter build macos --release
    # Zipped, not a bare .app: a release asset has to be a single file,
    # and ditto preserves the bundle's symlinks and permissions.
    APP=build/macos/Build/Products/Release/mytube.app
    ditto -c -k --keepParent "$APP" build/mytube-macos.zip
    finalize build/mytube-macos.zip macos zip arm64
    ;;

  keystore)
    # Run once. The key that signs the first APK you hand out is locked
    # in for that install forever: Android refuses an update signed with
    # a different key, and the only way out is uninstalling, which wipes
    # the queue and the downloads.
    if [[ -f android/key.properties ]]; then
      echo "android/key.properties already exists - refusing to overwrite." >&2
      echo "That key is the only thing that can update existing installs." >&2
      exit 1
    fi
    read -r -s -p "Keystore password (save this somewhere safe): " pw
    echo
    [[ -n "$pw" ]] || { echo "Empty password, aborting." >&2; exit 1; }

    # Kept outside the repo so it cannot be committed by accident, and
    # written as $HOME/... so one key.properties works on every machine
    # you build from - Gradle expands it (see android/app/build.gradle.kts).
    KEYSTORE="$HOME/.secrets/mytube-release-keystore.jks"
    mkdir -p "$(dirname "$KEYSTORE")"
    keytool -genkeypair -v -keystore "$KEYSTORE" -storetype PKCS12 -keyalg RSA -keysize 2048 -validity 10000 -alias mytube -dname "CN=MyTube" -storepass "$pw" -keypass "$pw"

cat > android/key.properties <<EOF
storeFile=\$HOME/.secrets/mytube-release-keystore.jks
storePassword=$pw
keyAlias=mytube
keyPassword=$pw
EOF

    echo
    echo "Keystore:      $KEYSTORE"
    echo "Referenced by: android/key.properties (git-ignored)"
    echo
    echo "BACK BOTH UP. Lose them and you can never update an installed"
    echo "copy again - only uninstall and reinstall."
    echo
    echo "To build on another machine, copy both files across; git will"
    echo "not carry them. key.properties needs no edits."
    ;;

  install)
    adb install -r "$OUTPUT_DIR/MyTube_${VERSION}_android_arm64.apk"
    ;;

  logs)    adb logcat -v time -s YtdlpPlugin:V flutter:V AndroidRuntime:E ;;
  analyze) flutter analyze --fatal-infos ;;
  test)    flutter test ;;
  clean)   flutter clean && flutter pub get ;;

  menu)
    usage
    read -r -p $'\nTask (number or name, blank to quit): ' choice
    [[ -n "$choice" ]] || exit 0
    if [[ "$choice" =~ ^[0-9]+$ ]]; then
      # Guard the range explicitly: bash reads a negative index as
      # counting back from the end, so a stray 0 would run the last task.
      if (( choice < 1 || choice > ${#TASKS[@]} )); then
        echo "No task numbered $choice." >&2
        exit 1
      fi
      entry="${TASKS[$((choice - 1))]}"
      choice="${entry%%:*}"
    fi
    exec "$0" "$choice"
    ;;
  *)
    echo "Unknown task: $1" >&2
    usage
    exit 1
    ;;
esac
