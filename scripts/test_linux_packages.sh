#!/usr/bin/env bash
#
# Tries the Linux packages on a system that has never had libmpv or
# ffmpeg installed: every bundled binary resolves all of its libraries,
# the bundled ffmpeg runs, and the app starts and stays up with no
# startup error. Meant for a throwaway container, since it installs
# packages as root:
#
#   docker run --rm -v "$PWD:/src" -w /src ubuntu:24.04 \
#     scripts/test_linux_packages.sh build/outputs

set -euo pipefail

OUT="$(cd "${1:-build/outputs}" && pwd)"
APPIMAGE="$(ls "$OUT"/*.AppImage)"
DEB="$(ls "$OUT"/*.deb)"

fail() { printf 'FAIL: %b\n' "$*" >&2; exit 1; }

echo "--- PREPARING A CLEAN SYSTEM ---"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
# What any desktop has anyway -- GTK, ALSA, a GL implementation, an X
# server to draw on -- and nothing of libmpv or ffmpeg. libgles2 because
# the Flutter engine opens libGLESv2.so.2 at startup and aborts without.
apt-get install -y -qq --no-install-recommends \
  libgtk-3-0t64 libasound2t64 libgl1 libegl1 libgles2 libgl1-mesa-dri \
  xvfb xauth ca-certificates \
  >/dev/null
if ldconfig -p | grep -q 'libmpv\.so'; then fail "libmpv is installed here"; fi
if command -v ffmpeg >/dev/null; then fail "ffmpeg is installed here"; fi

# The app and the two ffmpeg tools, in bundle $1, find every library
# they load. Every bundled library is loaded by one of the three, so this
# covers them all -- and asking each file one at a time would not: the
# Flutter plugins find libflutter_linux_gtk.so only because the
# executable has already loaded it, which ldd on a plugin alone cannot
# see.
check_resolves() {
  local missing="" f
  for f in "$1/mytube" "$1/ffmpeg" "$1/ffprobe"; do
    missing+="$(ldd "$f" | grep 'not found' | sed "s|^|$f:|" || true)"
  done
  [[ -z "$missing" ]] || fail "unresolved libraries:\n$missing"
  echo "ok: the app, ffmpeg and ffprobe in $1 resolve every library"
}

# Starts the app under Xvfb and expects it still running after 20s, with
# no startup error, and -- if it got as far as looking -- using the
# ffmpeg bundled at $2 rather than none.
check_starts() {
  local cmd="$1" ffmpeg="$2" log rc
  log="$(mktemp)"
  set +e
  MYTUBE_VERBOSE=1 xvfb-run -a timeout 20 "$cmd" >"$log" 2>&1
  rc=$?
  set -e
  if [[ $rc -ne 124 ]]; then
    cat "$log"; fail "$cmd exited with $rc instead of staying up"
  fi
  # The app's own startup errors (media_kit failing to load libmpv lands
  # here), the loader's, and anything uncaught.
  if grep -E '\[startup\] ERROR|error while loading shared libraries|[Cc]annot find libmpv|Unhandled Exception' "$log"; then
    cat "$log"; fail "$cmd logged an error at startup"
  fi
  if grep -q 'resolved yt-dlp=' "$log"; then
    grep -q "ffmpeg=$ffmpeg\b" "$log" || {
      grep 'resolved yt-dlp=' "$log"; fail "the app did not pick the bundled ffmpeg"
    }
    echo "ok: the app resolved the bundled ffmpeg"
  fi
  echo "ok: $cmd stayed up for 20s"
}

echo "--- APPIMAGE ---"
cd "$(mktemp -d)"
"$APPIMAGE" --appimage-extract >/dev/null
check_resolves squashfs-root/usr/bin
squashfs-root/usr/bin/ffmpeg -hide_banner -version | head -n1
check_starts "$PWD/squashfs-root/AppRun" "$PWD/squashfs-root/usr/bin/ffmpeg"

echo "--- DEB ---"
apt-get install -y -qq --no-install-recommends "$DEB" >/dev/null
if ldconfig -p | grep -q 'libmpv\.so'; then fail "the .deb pulled in a system libmpv"; fi
if command -v ffmpeg >/dev/null; then fail "the .deb pulled in a system ffmpeg"; fi
check_resolves /opt/com.mytube.app
check_starts /usr/bin/mytube /opt/com.mytube.app/ffmpeg

echo "PASS: both packages run on a system without libmpv or ffmpeg."
