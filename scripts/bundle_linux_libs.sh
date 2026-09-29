#!/usr/bin/env bash
#
# Copies libmpv and the ffmpeg command-line tools into a Linux release
# bundle, along with every library they need that a desktop cannot be
# assumed to have, so the AppImage and the .deb work on a machine with
# neither installed.
#
#   scripts/bundle_linux_libs.sh BUNDLE_DIR
#
# BUNDLE_DIR is a copy of build/linux/x64/release/bundle, laid out as
# Flutter leaves it: the executable at the top, shared libraries in lib/.
# The libraries are taken from the build host, so it needs libmpv-dev
# (which the build needs anyway), ffmpeg and patchelf installed.
#
# What stays with the host is decided by a rule rather than a hand-kept
# list: anything libflutter_linux_gtk.so already needs from the system.
# A machine that can run the app at all has those, and a second copy in
# the bundle would be worse than none -- GTK loads the system glib, and a
# bundled glib found first would be bound in its place. On top of that,
# the libraries that have to match the host's C library, GPU driver or
# sound setup are never copied, whoever asks for them.

set -euo pipefail

BUNDLE="${1:?usage: $0 BUNDLE_DIR}"
LIB="$BUNDLE/lib"
PLUGIN="$LIB/libmedia_kit_video_plugin.so"

for tool in patchelf ffmpeg ffprobe dpkg-query; do
  command -v "$tool" >/dev/null || {
    echo "Error: $tool not found. Install: sudo apt install patchelf ffmpeg" >&2
    exit 1
  }
done
[[ -f "$PLUGIN" && -f "$LIB/libflutter_linux_gtk.so" ]] || {
  echo "Error: $BUNDLE does not look like a Flutter Linux bundle." >&2
  exit 1
}

# `ldd` prints the whole transitive closure as "soname => /path (addr)".
closure() { ldd "$@" | awk '$2 == "=>" && $3 ~ /^\// {print $1, $3}'; }

# The libmpv the media_kit_video plugin was linked against, found the way
# the loader would find it rather than by guessing a soname.
read -r LIBMPV_SONAME LIBMPV_PATH < <(closure "$PLUGIN" | grep '^libmpv\.so') || true
[[ -n "${LIBMPV_PATH:-}" ]] || {
  echo "Error: the media_kit_video plugin does not resolve libmpv. Install libmpv-dev." >&2
  exit 1
}
FFMPEG="$(command -v ffmpeg)"
FFPROBE="$(command -v ffprobe)"

HOST_PROVIDED="$(closure "$LIB/libflutter_linux_gtk.so" | awk '{print $1}' | sort -u)"

# glibc, the C++ runtime, the GL stack and ALSA belong to the host.
NEVER_BUNDLE='^(ld-linux.*|lib(c|m|dl|pthread|rt|resolv|util|mvec|anl|thread_db|BrokenLocale|nss_[a-z]+)|libstdc\+\+|libgcc_s|lib(GL|EGL|GLX|GLdispatch|OpenGL|GLESv[12]_CM|GLESv2|gbm|drm|glapi)|libasound)\.so'

echo "--- BUNDLING $LIBMPV_SONAME AND FFMPEG ---"
copied=()
declare -A source_of=([ffmpeg]="$FFMPEG" [ffprobe]="$FFPROBE")
while read -r soname path; do
  grep -qxF "$soname" <<<"$HOST_PROVIDED" && continue
  [[ "$soname" =~ $NEVER_BUNDLE ]] && continue
  [[ -e "$LIB/$soname" ]] && continue
  cp -L "$path" "$LIB/$soname"
  chmod 644 "$LIB/$soname"
  copied+=("$soname")
  source_of[$soname]="$path"
done < <({ echo "$LIBMPV_SONAME $LIBMPV_PATH"; closure "$LIBMPV_PATH" "$FFMPEG" "$FFPROBE"; } | sort -u)

cp -L "$FFMPEG" "$FFPROBE" "$BUNDLE/"

# Each copied library looks for its own dependencies beside itself.
# RUNPATH is not inherited, so every file that loads one needs its own:
# the plugin that pulls in libmpv, each copied library, and the two
# tools one directory up. No LD_LIBRARY_PATH, which would leak into the
# yt-dlp child and hand it these libraries in place of its own.
for soname in "${copied[@]}"; do
  patchelf --set-rpath '$ORIGIN' "$LIB/$soname"
done
patchelf --set-rpath '$ORIGIN' "$PLUGIN"
patchelf --set-rpath '$ORIGIN/lib' "$BUNDLE/ffmpeg" "$BUNDLE/ffprobe"

# Which distro package each copied file came from, and at what version:
# these are redistributed binaries, so their source has to be findable.
{
  echo "Libraries bundled from $(. /etc/os-release && echo "$PRETTY_NAME")."
  echo "Source for each: apt-get source <package>=<version>"
  echo
  for f in "${copied[@]}" ffmpeg ffprobe; do
    # readlink -f turns /lib/x86_64-linux-gnu/libfoo.so.1, which is where
    # ldd finds it on a merged-/usr system, into the /usr/lib file that
    # dpkg actually registered.
    pkg="$(dpkg -S "$(readlink -f "${source_of[$f]}")" 2>/dev/null | head -n1 | cut -d: -f1 || true)"
    ver=""
    [[ -n $pkg ]] && ver="$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)"
    printf '%-40s %s %s\n' "$f" "${pkg:-unknown}" "$ver"
  done
  echo
  "$FFMPEG" -hide_banner -version | grep -E '^(ffmpeg version|configuration:)'
} > "$BUNDLE/bundled-libraries.txt"

echo "Bundled ${#copied[@]} libraries, $(du -sh "$LIB" | cut -f1) in lib/ now. Largest:"
(cd "$LIB" && du -h "${copied[@]}" | sort -rh | head -n 12) || true
