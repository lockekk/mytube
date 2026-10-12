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
#
# Both arrays here can be empty, so each is expanded as
# ${A[@]+"${A[@]}"}: the bash 3.2 a Mac ships with calls a plain
# "${A[@]}" of an empty array unbound, and set -u stops the script.
DART_DEFINES=()
VERBOSE_TAG=""
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --verbose|-v) MYTUBE_VERBOSE=1 ;;
    *)            ARGS+=("$arg") ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}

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
  "ios:build and install on an iPhone or iPad (yours, signed by your team)"
  "ios-ipa:build an ad hoc .ipa for your team's registered iPhones and iPads"
  "apk:build the release APK (arm64)"
  "appimage:build a Linux AppImage"
  "deb:build a Linux .deb package"
  "macos-build:build the macOS app as a dmg"
  "macos-release:build the Mac dmg from the release tag and add it to that GitHub release"
  "keystore:create the release signing key (once, before the first release)"
  "install:adb install the APK from build/outputs"
  "logs:tail this app's device logs"
  "ios-log:copy the log off an iPhone or iPad (a --verbose build writes one)"
  "analyze:flutter analyze --fatal-infos"
  "test:flutter test"
  "clean:flutter clean, then pub get"
)

# Picks one iOS device and leaves its id in IOS_DEVICE_ID.
#
# `flutter run -d ios` does not work: -d matches an id or a name, and
# neither a device's UDID nor its name contains "ios". Wireless devices
# also need longer than Flutter's default to be found. Both lessons from
# score-cut's runner, which this follows.
select_ios_device() {
  IOS_DEVICE_ID=""
  command -v jq >/dev/null || { echo "jq is needed to pick an iOS device." >&2; return 1; }
  echo "Looking for iOS devices (waiting for wireless ones)..." >&2
  local devices count pick
  devices=$(flutter devices --machine --device-timeout 15 2>/dev/null \
    | jq -r '.[] | select((.targetPlatform // "") | startswith("ios"))
                 | select(.isSupported == true) | "\(.id)\t\(.name)"')
  count=$(printf '%s\n' "$devices" | grep -c . || true)
  if [[ "$count" -eq 0 ]]; then
    echo "No iOS device found. Is it unlocked, trusted, and (if wireless) on this network?" >&2
    return 1
  fi
  if [[ "$count" -eq 1 ]]; then
    IOS_DEVICE_ID=$(printf '%s\n' "$devices" | cut -f1)
    echo "Using $(printf '%s\n' "$devices" | cut -f2) ($IOS_DEVICE_ID)" >&2
    return 0
  fi
  printf '%s\n' "$devices" | awk -F'\t' '{ printf "  %d) %s (%s)\n", NR, $2, $1 }' >&2
  read -r -p "Install to which device? " pick
  IOS_DEVICE_ID=$(printf '%s\n' "$devices" | sed -n "${pick}p" | cut -f1)
  [[ -n "$IOS_DEVICE_ID" ]] || { echo "No device numbered $pick." >&2; return 1; }
}

# Stages yt-dlp and the worker for an iOS build (scripts/stage_ios_python.sh)
# and takes the variables it prints. Captured before the eval rather than
# inside it: eval of a $(...) that failed still succeeds, so set -e never
# saw staging fail and the build went on with whatever an earlier run had
# left in the plugin.
stage_ios_python() {
  local staged
  staged=$(scripts/stage_ios_python.sh)
  eval "$staged"
}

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
  android) flutter run --release --target-platform android-arm64 ${DART_DEFINES[@]+"${DART_DEFINES[@]}"} ;;

  ios)
    # Signed with the team in the Xcode project, for devices registered
    # to it -- this is not an App Store build and never will be. The
    # Python half (yt-dlp and the worker in ios/python) is staged first;
    # see scripts/stage_ios_python.sh.
    select_ios_device
    stage_ios_python
    flutter run --release -d "$IOS_DEVICE_ID" --device-timeout 30 ${DART_DEFINES[@]+"${DART_DEFINES[@]}"}
    ;;

  ios-ipa)
    # For a device that is not on this Mac: the .ipa can be sent, and
    # installed by dragging it onto the device in Finder. It still needs
    # Developer Mode on, as `ios` does -- since iOS 16 an ad hoc build
    # opens without it no more than a development one does.
    #
    # It runs only on the devices registered to the team when it was
    # built -- that list is sealed into it -- so register a new device
    # on developer.apple.com first, then build. The list is printed at
    # the end to check against. Not one to attach to a public release:
    # it opens on none but those devices, and its signature names the
    # account holder -- so it goes to build/private, not build/outputs.
    stage_ios_python
    flutter build ipa --release --export-method ad-hoc ${DART_DEFINES[@]+"${DART_DEFINES[@]}"}
    OUTPUT_DIR="build/private"
    finalize build/ios/ipa/mytube.ipa "ios${VERBOSE_TAG}" ipa arm64
    profile=$(unzip -p "$OUTPUT_DIR/MyTube_${VERSION}_ios${VERBOSE_TAG}_arm64.ipa" \
      Payload/Runner.app/embedded.mobileprovision | security cms -D 2>/dev/null)
    echo "Runs until $(plutil -extract ExpirationDate raw -o - - <<<"$profile"), on:"
    plutil -extract ProvisionedDevices json -o - - <<<"$profile" | jq -r '.[] | "  " + .'
    ;;

  apk)
    # arm64 only: the bundled Python, ffmpeg and libmpv runtimes are
    # per-ABI, so building all three would triple the APK for hardware
    # this app never runs on. (Set here, not in Gradle — the Flutter
    # Gradle plugin overwrites abiFilters from --target-platform.)
    flutter build apk --release --target-platform android-arm64 ${DART_DEFINES[@]+"${DART_DEFINES[@]}"}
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

  macos-release)
    # CI publishes the release for a tag with everything but the Mac dmg;
    # this builds the dmg and adds it, with its line in SHA256SUMS.txt.
    # Built from a clean checkout of the tag in /tmp, with a pub cache of
    # its own: the compilers write source and object paths into the
    # binaries, and a path under $HOME names this machine's user.
    tag="v${VERSION}"
    gh release view "$tag" >/dev/null 2>&1 || {
      echo "No GitHub release $tag yet. Push the tag and let release.yml publish it first." >&2
      exit 1
    }
    work=/tmp/mytube-release
    export PUB_CACHE=/tmp/mytube-pub-cache
    git worktree remove --force "$work" 2>/dev/null || rm -rf "$work"
    git fetch -q origin "refs/tags/$tag:refs/tags/$tag" 2>/dev/null || true
    git worktree add --detach "$work" "$tag"
    (cd "$work" && flutter pub get && ./run_task.sh macos-build)

    app="$work/build/macos/Build/Products/Release/MyTube.app"
    if grep -rqaF -e "$HOME" -e "$PWD" -e "$(pwd -P)" "$app"; then
      echo "Error: the app still carries a path from this machine, in:" >&2
      grep -rlaF -e "$HOME" -e "$PWD" -e "$(pwd -P)" "$app" >&2
      exit 1
    fi

    dmg="MyTube_${VERSION}_macos_arm64.dmg"
    mkdir -p "$OUTPUT_DIR"
    cp "$work/$OUTPUT_DIR/$dmg" "$OUTPUT_DIR/$dmg"
    sums=$(mktemp -d)
    gh release download "$tag" --pattern SHA256SUMS.txt --dir "$sums"
    { grep -vF "$dmg" "$sums/SHA256SUMS.txt" || true
      (cd "$OUTPUT_DIR" && shasum -a 256 "$dmg"); } > "$sums/merged"
    mv "$sums/merged" "$sums/SHA256SUMS.txt"
    gh release upload "$tag" "$OUTPUT_DIR/$dmg" "$sums/SHA256SUMS.txt" --clobber
    rm -rf "$sums"
    git worktree remove --force "$work"
    echo "Added $dmg to https://github.com/lockekk/mytube/releases/tag/$tag"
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

  ios-log)
    # A release build on iOS prints to no console that can be attached
    # to, so `./run_task.sh ios --verbose` writes its log into the app's
    # own storage instead, and this fetches it.
    select_ios_device
    mkdir -p build
    xcrun devicectl device copy from --device "$IOS_DEVICE_ID" \
      --domain-type appDataContainer --domain-identifier com.lockekk.mytube \
      --source "Library/Application Support/mytube.log" \
      --destination build/ios-mytube.log >/dev/null
    tail -n 200 build/ios-mytube.log
    echo "(whole log: build/ios-mytube.log)"
    ;;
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
