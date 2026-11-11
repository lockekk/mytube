#!/bin/bash

# MyTube Build & Task Runner.  ./run_task.sh [task]   (no task = menu)
#
# Builds are --release on purpose: the yt-dlp bridge, playback and the
# background service all behave differently under a debug engine.
#
# Finished artifacts are renamed and collected into build/outputs, so what
# lands there is ready to attach to a GitHub release as-is. CI calls the
# apk, appimage and deb tasks by name, so those names have to stay.

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# Ensure flutter is in path
if [ -d "$HOME/.local/flutter/bin" ]; then
    export PATH="$HOME/.local/flutter/bin:$PATH"
fi

# This project is pinned to one Flutter version (FLUTTER_VERSION in
# .github/workflows/ci.yml and release.yml); upgrade by bumping all three
# together. Warn at startup so a mismatched SDK is obvious before a long
# build fails deep in compilation.
EXPECTED_FLUTTER_VERSION="3.47.8"

check_flutter_version() {
    local detected
    detected=$(flutter --version 2>/dev/null | grep -m1 '^Flutter ' | awk '{print $2}')
    if [ -z "$detected" ]; then
        echo "⚠️  Could not determine the Flutter version (is flutter on PATH?)."
        return 0
    fi
    if [ "$detected" != "$EXPECTED_FLUTTER_VERSION" ]; then
        echo "⚠️  Flutter $detected detected — this project is pinned to $EXPECTED_FLUTTER_VERSION (matches CI)."
        echo "    To pin: git -C \"\$HOME/.local/flutter\" checkout -f $EXPECTED_FLUTTER_VERSION && flutter --version"
        echo ""
    fi
}

# arm64 only: the bundled Python, ffmpeg and libmpv runtimes are per-ABI,
# so building the other ABIs would triple the APK for hardware this app
# never runs on. (Set here, not in Gradle — the Flutter Gradle plugin
# overwrites abiFilters from --target-platform.)
ANDROID_TARGETS="--target-platform android-arm64"

ANDROID_PACKAGE="com.mytube.app"

# Turns DebugLogger on in a build that is otherwise a normal release one.
# Compiled in, because Android and iOS give an app no environment to read:
# without it a release build could not be traced on the very device it was
# misbehaving on. Desktop builds take it the same way.
VERBOSE_DEFINE="--dart-define=MYTUBE_VERBOSE=true"

# Pick a single adb device and store the selector in ADB_SELECTOR so the
# install/launch calls below are unambiguous. adb's bare commands fail with
# "more than one device/emulator" whenever two transports are present — most
# often the same phone connected twice over wireless (adb-tls-connect), not two
# real devices. With one device we target it by serial; with several we prompt.
select_adb_device() {
    ADB_SELECTOR=()
    if ! command -v adb &> /dev/null; then
        echo "Error: adb not found in PATH."
        return 1
    fi
    local serials
    serials=$(adb devices | awk '$2 == "device" { print $1 }')
    local count
    count=$(printf '%s\n' "$serials" | grep -c .)
    if [ "$count" -eq 0 ]; then
        echo "No authorized adb device found (is a device connected and unlocked?)."
        return 1
    fi
    if [ "$count" -eq 1 ]; then
        ADB_SELECTOR=(-s "$serials")
        return 0
    fi
    echo "Multiple adb devices detected (one phone connected twice over wireless will show up here):"
    local i=1
    local serial
    while IFS= read -r serial; do
        echo "  $i) $serial"
        i=$((i + 1))
    done <<< "$serials"
    local pick
    read -p "Select device: " pick
    local chosen
    chosen=$(printf '%s\n' "$serials" | sed -n "${pick}p")
    if [ -z "$chosen" ]; then
        echo "Invalid selection."
        return 1
    fi
    ADB_SELECTOR=(-s "$chosen")
    return 0
}

# Builds a release APK and installs it on a phone over adb, keeping the
# app's data. Extra arguments go to `flutter build apk`.
install_android() {
    select_adb_device || return 1
    run_flutter_with_build_timer flutter build apk --release $ANDROID_TARGETS "$@"
    if [ $? -ne 0 ]; then
        echo "Android APK build failed."
        return 1
    fi
    echo "Installing to device via adb..."
    # -r keeps the queue and the downloads. A refused install (a newer
    # versionCode on the device, or a different signing key) is reported
    # and left alone: getting past it means uninstalling, which wipes both.
    if ! adb "${ADB_SELECTOR[@]}" install -r build/app/outputs/flutter-apk/app-release.apk; then
        echo "adb install failed. Not uninstalling: that would wipe the queue and the downloads."
        return 1
    fi
    echo "Installed. Launching..."
    adb "${ADB_SELECTOR[@]}" shell am start -n "$ANDROID_PACKAGE/.MainActivity" >/dev/null 2>&1 \
        || echo "Launch skipped — start MyTube from the app drawer."
}

# Print "id<TAB>name" for each connected physical iOS device; a release build
# can't run on a Simulator. Wireless devices need a longer discovery window
# than the default, hence the explicit --device-timeout.
discover_ios_devices() {
    flutter devices --machine --device-timeout 15 2>/dev/null \
        | jq -r '.[] | select((.targetPlatform // "") | startswith("ios")) | select(.isSupported == true) | select(.emulator == false) | "\(.id)\t\(.name)"'
}

# Pick a single iOS device from discover_ios_devices output ($1) and store its
# id in IOS_DEVICE_ID. `flutter run -d ios` does not work: -d matches a device
# id, name, or prefix, and neither a physical device's UDID nor its name
# contains "ios", so Flutter reports "No supported devices found".
select_ios_device() {
    IOS_DEVICE_ID=""
    local devices="$1"
    local count
    count=$(printf '%s\n' "$devices" | grep -c .)
    if [ "$count" -eq 0 ]; then
        echo "No iOS device found. Is it connected, unlocked, and trusted?"
        echo "(For a wireless device, keep it on the same network and paired in Xcode.)"
        return 1
    fi
    if [ "$count" -eq 1 ]; then
        IOS_DEVICE_ID=$(printf '%s\n' "$devices" | cut -f1)
        echo "Using iOS device: $(printf '%s\n' "$devices" | cut -f2) ($IOS_DEVICE_ID)"
        return 0
    fi
    echo "Multiple iOS devices detected:"
    local i=1
    local id name
    while IFS=$'\t' read -r id name; do
        echo "  $i) $name ($id)"
        i=$((i + 1))
    done <<< "$devices"
    local pick
    read -p "Select iOS device: " pick
    local chosen
    chosen=$(printf '%s\n' "$devices" | sed -n "${pick}p" | cut -f1)
    if [ -z "$chosen" ]; then
        echo "Invalid selection."
        return 1
    fi
    IOS_DEVICE_ID="$chosen"
    return 0
}

# Stages yt-dlp and the worker for an iOS build (scripts/stage_ios_python.sh)
# and takes the variables it prints. Captured before the eval rather than
# inside it: eval of a $(...) that failed still succeeds, so a failed staging
# went unnoticed and the build went on with whatever an earlier run had left
# in the plugin.
stage_ios_python() {
    local staged
    staged=$(scripts/stage_ios_python.sh) || { echo "Staging the iOS Python failed."; return 1; }
    eval "$staged"
}

# Builds for iOS, then installs and starts it on a device. Signed with the
# team in the Xcode project, for devices registered to it — this is not an
# App Store build and never will be. Extra arguments go to `flutter build ios`.
run_ios() {
    if ! command -v jq >/dev/null 2>&1; then
        echo "jq is required to pick an iOS device but was not found."
        return 1
    fi
    stage_ios_python || return 1
    # Look for the device while the build runs, so the install starts
    # right after it.
    local devices_file
    devices_file=$(mktemp)
    discover_ios_devices > "$devices_file" &
    local discovery_pid=$!
    run_flutter_with_build_timer flutter build ios --release "$@"
    if [ $? -ne 0 ]; then
        kill "$discovery_pid" 2>/dev/null
        rm -f "$devices_file"
        echo "iOS build failed."
        return 1
    fi
    wait "$discovery_pid"
    local devices
    devices=$(cat "$devices_file")
    rm -f "$devices_file"
    select_ios_device "$devices" || return 1
    echo "Launching RELEASE build on $IOS_DEVICE_ID..."
    flutter run --release -d "$IOS_DEVICE_ID" --device-timeout 30 \
        --use-application-binary build/ios/iphoneos/Runner.app
}

# Installs the dmg in build/outputs into /Applications the way a user would
# get it: mounted, and the app copied out of it. The app's data lives in
# ~/Library, not in the bundle, so replacing the bundle keeps the queue and
# the downloads.
install_macos_dmg() {
    local dmg="$OUTPUT_DIR/MyTube_${VERSION}_macos_arm64.dmg"
    local dest="/Applications/MyTube.app"
    if [ ! -f "$dmg" ]; then
        echo "Error: $dmg not found."
        return 1
    fi

    # A running copy keeps its old code mapped and would be replaced
    # under its feet, so ask it to quit and wait for it to go.
    if pgrep -ixq mytube; then
        echo "Quitting the running MyTube..."
        osascript -e 'quit app "MyTube"' >/dev/null 2>&1
        local i
        for i in $(seq 1 20); do
            pgrep -ixq mytube || break
            sleep 0.5
        done
        if pgrep -ixq mytube; then
            echo "MyTube is still running. Quit it and run this again."
            return 1
        fi
    fi

    local mnt
    mnt=$(mktemp -d)
    echo "Mounting $dmg..."
    if ! hdiutil attach -nobrowse -readonly -noautoopen -quiet -mountpoint "$mnt" "$dmg"; then
        rmdir "$mnt"
        echo "Could not mount $dmg."
        return 1
    fi

    # Copied next to the old one first and swapped in after, so a failed
    # copy leaves the installed app as it was. ditto, as in create_dmg.sh,
    # to keep the framework symlinks and the signature intact.
    local status=0
    rm -rf "$dest.new"
    if ditto "$mnt/MyTube.app" "$dest.new"; then
        rm -rf "$dest" && mv "$dest.new" "$dest" || status=1
    else
        rm -rf "$dest.new"
        status=1
    fi
    hdiutil detach -quiet "$mnt" || hdiutil detach -force -quiet "$mnt"
    rmdir "$mnt" 2>/dev/null

    if [ "$status" -ne 0 ]; then
        echo "Install into /Applications failed."
        return 1
    fi
    echo "Installed $dest ($VERSION). Launching..."
    open "$dest"
}

# Installs the deb in build/outputs with dpkg, the way a user would. dpkg
# rather than `apt install ./file.deb`: it also reinstalls a build with
# the same version number, which apt skips as already installed. The app's
# data lives in the home folder, so the queue and downloads are kept.
install_linux_deb() {
    local deb="$OUTPUT_DIR/MyTube_${VERSION}_linux_x64.deb"
    if [ ! -f "$deb" ]; then
        echo "Error: $deb not found."
        return 1
    fi
    # There is no polite way to ask a Linux app to quit, and killing it
    # could cut off a download midway, so leave closing it to the user.
    if pgrep -x mytube >/dev/null; then
        echo "MyTube is running. Close it and run this again."
        return 1
    fi
    echo "Installing $deb (needs sudo)..."
    if ! sudo dpkg -i "$deb"; then
        # Usually a missing dependency: dpkg leaves the package unpacked
        # but unconfigured, and apt fetches what it needs.
        echo "dpkg could not finish; letting apt fetch the dependencies..."
        sudo apt-get install -f -y || { echo "Install failed."; return 1; }
    fi
    echo "Installed mytube ($VERSION)."
    if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
        echo "Launching..."
        setsid mytube >/dev/null 2>&1 < /dev/null &
    fi
}

format_duration() {
    local elapsed="$1"
    local minutes=$((elapsed / 60))
    local seconds=$((elapsed % 60))
    printf "%dm %02ds" "$minutes" "$seconds"
}

is_timed_input() {
    local input_lower
    input_lower=$(echo "$1" | tr '[:upper:]' '[:lower:]')
    case "$input_lower" in
        1|"run"|"release"|\
        1r|"release-clean"|"final"|\
        3|"android"|\
        4|"linux"|"appimage"|"deb"|"install-deb"|\
        6|"apk"|\
        7|"macos"|"dmg"|"macos-build"|"install-dmg"|"mac-install"|\
        9|"ios"|"ios-ipa"|"ipa"|\
        10|"dry"|"dry-build")
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

run_timed_task() {
    local input="$1"
    # Fresh Linux bundle per top-level task, so re-selecting a package in
    # one interactive session rebuilds rather than reusing an earlier bundle.
    LINUX_BUILT=0
    if ! is_timed_input "$input"; then
        process_input "$@"
        return $?
    fi

    INLINE_BUILD_TIMER_USED=0
    local start_time=$SECONDS
    process_input "$@"
    local status=$?
    local elapsed=$((SECONDS - start_time))

    if [ "$status" -eq 0 ] && [ "${INLINE_BUILD_TIMER_USED:-0}" -eq 1 ]; then
        return "$status"
    fi

    printf "Task time: "
    format_duration "$elapsed"
    printf "\n"

    return "$status"
}

# Flutter's Linux asset step re-subsets the icon fonts only when pubspec.yaml
# or the fonts change, so an incremental release build that starts using a new
# icon ships a font without its glyph and the icon draws blank.
reset_icon_font_subset() {
    rm -f .dart_tool/flutter_build/*/release_bundle_linux-*_assets.stamp
}

run_flutter_with_build_timer() {
    reset_icon_font_subset
    INLINE_BUILD_TIMER_USED=1
    local build_start
    build_start=$(date +%s)
    local build_time_printed=0
    local build_elapsed=0
    "$@" 2>&1 | while IFS= read -r line; do
        printf "%s\n" "$line"
        if [[ "$build_time_printed" -eq 0 && "$line" == *"Built build/"* ]]; then
            build_elapsed=$(($(date +%s) - build_start))
            printf "Build time: "
            format_duration "$build_elapsed"
            printf "\n"
            build_time_printed=1
        fi
    done
    return "${PIPESTATUS[0]}"
}

# Distribution Config
OUTPUT_DIR="build/outputs"
VERSION=$(grep '^version:' pubspec.yaml | head -n1 | awk '{print $2}' | cut -d'+' -f1)

desktop_device() {
    if [ "$(uname -s)" = "Darwin" ]; then
        echo "macos"
    else
        echo "linux"
    fi
}

# Android and macOS are arm64-only, Linux is x64; every call passes its arch
# explicitly, so there is nothing to detect here.
# finalize_artifact <source> <os-tag> <ext> <arch> [dir]
#   -> <dir, default build/outputs>/MyTube_<ver>_<os-tag>_<arch>.<ext>
finalize_artifact() {
    local source_file="$1"
    local os_tag="$2"
    local ext="$3"
    local arch="$4"
    local dir="${5:-$OUTPUT_DIR}"
    local final_name="MyTube_${VERSION}_${os_tag}_${arch}.${ext}"

    if [ ! -e "$source_file" ]; then
        echo "Error: Source artifact not found: $source_file"
        return 1
    fi
    mkdir -p "$dir"
    rm -rf "${dir:?}/$final_name"
    mv "$source_file" "$dir/$final_name"
    local size_mb
    size_mb=$(du -sm "$dir/$final_name" | awk '{print $1}')
    echo "Artifact finalized: $dir/$final_name (${size_mb} MB)"
}

# Builds the Linux release bundle, once per top-level task. run_timed_task
# resets LINUX_BUILT at the start of every top-level task, so an artifact
# never packages a leftover bundle from an earlier build.
LINUX_BUILT=0
build_linux_release() {
    if [ "$LINUX_BUILT" = "1" ]; then
        return 0
    fi
    echo "--- BUILDING LINUX RELEASE BUNDLE ---"
    reset_icon_font_subset
    flutter build linux --release
    local status=$?
    if [ "$status" -eq 0 ]; then
        LINUX_BUILT=1
    fi
    return "$status"
}

process_input() {
    local input="$1"
    local input_lower=$(echo "$input" | tr '[:upper:]' '[:lower:]')
    local os_name=$(uname -s)

    case "$input_lower" in
        1|"run"|"release")
            echo "--- BUILDING & RUNNING (RELEASE + VERBOSE LOGGING) ---"
            run_flutter_with_build_timer flutter run --release $VERBOSE_DEFINE -d "$(desktop_device)"
            if [ $? -ne 0 ]; then
                echo "Build or Run failed."
                return 1
            fi
            ;;
        1r|"release-clean"|"final")
            echo "--- BUILDING & RUNNING (RELEASE, FINAL-USER) ---"
            run_flutter_with_build_timer flutter run --release -d "$(desktop_device)"
            if [ $? -ne 0 ]; then
                echo "Build or Run failed."
                return 1
            fi
            ;;
        2|"clean")
            echo "--- CLEANING PROJECT ---"
            flutter clean
            flutter pub get
            echo "Clean complete."
            ;;
        3|"android")
            echo "--- ANDROID ---"
            echo "1) Build & install to phone via adb"
            echo "2) Build & install to phone via adb, verbose (logs to logcat)"
            echo "3) Build APK only"
            echo "4) Tail the app's device logs"
            read -p "Select Android task: " android_choice
            case "$android_choice" in
                1)
                    install_android || return 1
                    ;;
                2)
                    install_android $VERBOSE_DEFINE || return 1
                    ;;
                3)
                    process_input "apk" || return 1
                    ;;
                4)
                    process_input "logs" || return 1
                    ;;
                *)
                    echo "Invalid Android selection: $android_choice"
                    return 1
                    ;;
            esac
            ;;
        "logs")
            select_adb_device || return 1
            adb "${ADB_SELECTOR[@]}" logcat -v time -s YtdlpPlugin:V flutter:V AndroidRuntime:E
            ;;
        4|"linux")
            if [ "$os_name" = "Darwin" ]; then
                echo "Error: DEB / AppImage generation only supported on Linux."
                return 1
            fi
            echo "1) Build DEB package"
            echo "2) Build AppImage"
            echo "3) Build DEB package & install it"
            read -p "Select Linux package: " linux_choice
            case "$linux_choice" in
                1)
                    process_input "deb" || return 1
                    ;;
                2)
                    process_input "appimage" || return 1
                    ;;
                3)
                    process_input "install-deb" || return 1
                    ;;
                *)
                    echo "Invalid Linux selection: $linux_choice"
                    return 1
                    ;;
            esac
            ;;
        "appimage")
            if [ "$os_name" = "Darwin" ]; then
                echo "Error: AppImage generation only supported on Linux."
                return 1
            fi
            build_linux_release || return 1
            scripts/create_appimage.sh || return 1
            finalize_artifact "build_appimage/MyTube-${VERSION}-$(uname -m).AppImage" linux AppImage x64 || return 1
            ;;
        "install-deb")
            process_input "deb" || return 1
            install_linux_deb || return 1
            ;;
        "deb")
            if [ "$os_name" = "Darwin" ]; then
                echo "Error: DEB generation only supported on Linux."
                return 1
            fi
            build_linux_release || return 1
            scripts/create_deb.sh || return 1
            finalize_artifact "build_deb/mytube_${VERSION}_$(dpkg --print-architecture).deb" linux deb x64 || return 1
            ;;
        6|"apk")
            echo "--- BUILDING ANDROID APK (RELEASE) ---"
            flutter build apk --release $ANDROID_TARGETS
            if [ $? -ne 0 ]; then
                echo "Android APK build failed."
                return 1
            fi
            finalize_artifact build/app/outputs/flutter-apk/app-release.apk android apk arm64 || return 1
            ;;
        7|"macos")
            echo "--- MACOS ---"
            if [ "$os_name" != "Darwin" ]; then
                echo "Error: macOS builds only supported on macOS."
                return 1
            fi
            echo "1) Build DMG"
            echo "2) Build DMG & install it to /Applications"
            read -p "Select macOS task: " macos_choice
            case "$macos_choice" in
                1)
                    process_input "dmg" || return 1
                    ;;
                2)
                    process_input "install-dmg" || return 1
                    ;;
                *)
                    echo "Invalid macOS selection: $macos_choice"
                    return 1
                    ;;
            esac
            ;;
        "install-dmg"|"mac-install")
            process_input "dmg" || return 1
            install_macos_dmg || return 1
            ;;
        "dmg"|"macos-build")
            if [ "$os_name" != "Darwin" ]; then
                echo "Error: DMG generation only supported on macOS."
                return 1
            fi
            echo "--- BUILDING MACOS DMG ---"
            flutter build macos --release || return 1
            scripts/create_dmg.sh || return 1
            finalize_artifact "build_dmg/MyTube-${VERSION}-arm64.dmg" macos dmg arm64 || return 1
            ;;
        9|"ios")
            echo "--- iOS ---"
            if [ "$os_name" != "Darwin" ]; then
                echo "Error: iOS build only supported on macOS."
                return 1
            fi
            echo "1) Run on iPhone/iPad"
            echo "2) Run on iPhone/iPad, verbose (writes a log that 4 copies off)"
            echo "3) Build ad hoc IPA (for the team's registered devices)"
            echo "4) Copy the log off an iPhone/iPad"
            read -p "Select iOS task: " ios_choice
            case "$ios_choice" in
                1)
                    run_ios || return 1
                    ;;
                2)
                    run_ios $VERBOSE_DEFINE || return 1
                    ;;
                3)
                    process_input "ios-ipa" || return 1
                    ;;
                4)
                    process_input "ios-log" || return 1
                    ;;
                *)
                    echo "Invalid iOS selection: $ios_choice"
                    return 1
                    ;;
            esac
            ;;
        "ios-ipa"|"ipa")
            # For a device that is not on this Mac: the .ipa can be sent, and
            # installed by dragging it onto the device in Finder. It still
            # needs Developer Mode on — since iOS 16 an ad hoc build opens
            # without it no more than a development one does.
            #
            # It runs only on the devices registered to the team when it was
            # built — that list is sealed into it — so register a new device on
            # developer.apple.com first, then build. The list is printed at the
            # end to check against. Not one to attach to a public release: it
            # opens on none but those devices, and its signature names the
            # account holder — so it goes to build/private, not build/outputs.
            echo "--- BUILDING iOS IPA (AD HOC) ---"
            if [ "$os_name" != "Darwin" ]; then
                echo "Error: iOS build only supported on macOS."
                return 1
            fi
            stage_ios_python || return 1
            flutter build ipa --release --export-method ad-hoc
            if [ $? -ne 0 ]; then
                echo "iOS IPA build failed."
                return 1
            fi
            finalize_artifact build/ios/ipa/mytube.ipa ios ipa arm64 build/private || return 1
            local profile
            profile=$(unzip -p "build/private/MyTube_${VERSION}_ios_arm64.ipa" \
                Payload/Runner.app/embedded.mobileprovision | security cms -D 2>/dev/null)
            echo "Runs until $(plutil -extract ExpirationDate raw -o - - <<<"$profile"), on:"
            plutil -extract ProvisionedDevices json -o - - <<<"$profile" | jq -r '.[] | "  " + .'
            ;;
        "ios-log")
            # A release build on iOS prints to no console that can be attached
            # to, so the verbose build writes its log into the app's own
            # storage instead, and this fetches it.
            if ! command -v jq >/dev/null 2>&1; then
                echo "jq is required to pick an iOS device but was not found."
                return 1
            fi
            echo "Looking for iOS devices (waiting for wireless ones)..."
            select_ios_device "$(discover_ios_devices)" || return 1
            mkdir -p build
            xcrun devicectl device copy from --device "$IOS_DEVICE_ID" \
                --domain-type appDataContainer --domain-identifier com.lockekk.mytube \
                --source "Library/Application Support/mytube.log" \
                --destination build/ios-mytube.log >/dev/null || return 1
            tail -n 200 build/ios-mytube.log
            echo "(whole log: build/ios-mytube.log)"
            ;;
        10|"dry"|"dry-build")
            echo "--- DRY BUILD (RELEASE) ---"
            local build_status build_path
            if [ "$os_name" = "Darwin" ]; then
                flutter build macos --release
                build_status=$?
                build_path="build/macos/Build/Products/Release/MyTube.app"
            else
                build_linux_release
                build_status=$?
                build_path="build/linux/x64/release/bundle"
            fi
            if [ "$build_status" -ne 0 ]; then
                echo "Build failed."
                return 1
            fi
            if [ -e "$build_path" ]; then
                echo "Build size: $(du -sm "$build_path" | awk '{print $1}') MB ($build_path)"
            fi
            ;;
        "keystore")
            # Off the menu, since it is run once per project, but kept by
            # name: docs/RELEASING.md walks through it.
            #
            # Run once. The key that signs the first APK you hand out is
            # locked in for that install forever: Android refuses an update
            # signed with a different key, and the only way out is
            # uninstalling, which wipes the queue and the downloads.
            if [ -f android/key.properties ]; then
                echo "android/key.properties already exists - refusing to overwrite."
                echo "That key is the only thing that can update existing installs."
                return 1
            fi
            local pw
            read -r -s -p "Keystore password (save this somewhere safe): " pw
            echo
            if [ -z "$pw" ]; then
                echo "Empty password, aborting."
                return 1
            fi

            # Kept outside the repo so it cannot be committed by accident,
            # and written as $HOME/... so one key.properties works on every
            # machine you build from - Gradle expands it (see
            # android/app/build.gradle.kts).
            local keystore="$HOME/.secrets/mytube-release-keystore.jks"
            mkdir -p "$(dirname "$keystore")"
            keytool -genkeypair -v -keystore "$keystore" -storetype PKCS12 -keyalg RSA -keysize 2048 -validity 10000 -alias mytube -dname "CN=MyTube" -storepass "$pw" -keypass "$pw" || return 1

            cat > android/key.properties <<EOF
storeFile=\$HOME/.secrets/mytube-release-keystore.jks
storePassword=$pw
keyAlias=mytube
keyPassword=$pw
EOF

            echo
            echo "Keystore:      $keystore"
            echo "Referenced by: android/key.properties (git-ignored)"
            echo
            echo "BACK BOTH UP. Lose them and you can never update an installed"
            echo "copy again - only uninstall and reinstall."
            echo
            echo "To build on another machine, copy both files across; git will"
            echo "not carry them. key.properties needs no edits."
            ;;
        q|"quit"|"exit")
            echo "Exiting..."
            return 1
            ;;
        *)
            echo "Invalid selection: $input"
            # Fatal from the command line, so a mistyped task in CI fails
            # the job instead of passing with nothing built.
            [ "$INTERACTIVE" = "1" ] || return 1
            ;;
    esac
    return 0
}

check_flutter_version

# If argument supplied, run it and exit
if [ "$#" -gt 0 ]; then
    run_timed_task "$@"
    exit $?
fi

# Interactive mode
INTERACTIVE=1
while true; do
    echo ""
    echo "=================================================="
    echo "           MyTube Build & Task Runner             "
    echo "=================================================="
    echo "  1)  Build & Run (Release + verbose logging)"
    echo "  1r) Build & Run (Release, final-user, quiet)"
    echo "  2)  Clean (flutter clean & pub get)"
    echo "  3)  Android (Install via adb / APK / logs)"
    echo "  4)  Linux (DEB / AppImage / install DEB)"
    echo "  7)  macOS (DMG / install to /Applications)"
    echo "  9)  iOS (Run / ad hoc IPA / log)"
    echo "  10) Dry Build (Release)"
    echo "  q)  Quit"
    echo ""
    read -p "Select a task (1-10 or q): " input

    run_timed_task "$input"
    if [ $? -ne 0 ]; then
        break
    fi
done
