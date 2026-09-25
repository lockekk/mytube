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

# --verbose turns DebugLogger on in a build that is otherwise a normal
# release one. Accepted on any task, before or after it, and ignored by
# the tasks it means nothing to.
#
# It has to reach the two platforms by different routes. Linux and macOS
# read MYTUBE_VERBOSE from the environment at run time, so exporting it
# is enough. Android gives an app no environment to read, so there the
# flag has to be compiled in -- which is the whole reason this option
# exists: without it a release APK could not be traced on the very device
# it was misbehaving on, which is most of them.
DART_DEFINES=()
VERBOSE_TAG=""
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --verbose|-v) MYTUBE_VERBOSE=1 ;;
    *)            ARGS+=("$arg") ;;
  esac
done
set -- "${ARGS[@]}"

if [[ "${MYTUBE_VERBOSE:-}" == "1" ]]; then
  export MYTUBE_VERBOSE=1
  DART_DEFINES=(--dart-define=MYTUBE_VERBOSE=true)
  # Kept out of the release name: build/outputs is meant to be attached
  # to a GitHub release as-is, so a chatty APK must never land there
  # wearing the name of a quiet one.
  VERBOSE_TAG="-verbose"
fi

# Menu order. Each entry is "task:description"; the number shown is just
# the position here, so adding a task needs no other edit.
TASKS=(
  "linux:run on Linux"
  "macos:run on macOS"
  "android:run on a connected Android device"
  "apk:build the release APK (arm64)"
  "appimage:build a Linux AppImage"
  "deb:build a Linux .deb package"
  "macos-build:build the macOS app as a dmg"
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
  echo
  echo "Options:"
  echo "  --verbose  log to logcat (Android) or the console (Linux, macOS);"
  echo "             a verbose APK is named -verbose so it cannot be shipped"
}

case "${1:-menu}" in
  linux)   flutter run -d linux --release ;;
  macos)   flutter run -d macos --release ;;
  android) flutter run --release --target-platform android-arm64 "${DART_DEFINES[@]}" ;;

  apk)
    # arm64 only: the bundled Python, ffmpeg and libmpv runtimes are
    # per-ABI, so building all three would triple the APK for hardware
    # this app never runs on. (Set here, not in Gradle — the Flutter
    # Gradle plugin overwrites abiFilters from --target-platform.)
    flutter build apk --release --target-platform android-arm64 "${DART_DEFINES[@]}"
    finalize build/app/outputs/flutter-apk/app-release.apk "android${VERBOSE_TAG}" apk arm64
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
    scripts/create_dmg.sh
    finalize "build_dmg/MyTube-${VERSION}-arm64.dmg" macos dmg arm64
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
    adb install -r "$OUTPUT_DIR/MyTube_${VERSION}_android${VERBOSE_TAG}_arm64.apk"
    ;;

  logs)    adb logcat -v time -s YtdlpPlugin:V flutter:V AndroidRuntime:E ;;
  analyze) flutter analyze --fatal-infos ;;
  test)    flutter test ;;
  clean)   flutter clean && flutter pub get ;;

  menu)
    usage
    read -r -p $'\nTask (number or name, blank to quit): ' reply
    [[ -n "$reply" ]] || exit 0
    # Split the answer, so "4 --verbose" works here and not only on the
    # command line -- the menu is where a task is found in the first place.
    read -r -a picked <<<"$reply"
    choice="${picked[0]}"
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
    exec "$0" "$choice" "${picked[@]:1}" ${VERBOSE_TAG:+--verbose}
    ;;
  *)
    echo "Unknown task: $1" >&2
    usage
    exit 1
    ;;
esac
