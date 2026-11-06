# Third-party components

MyTube is licensed under the **GNU General Public License v3.0** — see
[LICENSE](LICENSE). That is not a free choice: the Android build links
against `youtubedl-android`, which is GPL-3.0, and GPL-3.0 propagates to
the combined work.

What follows is what MyTube ships, per platform, and under what terms.

## What is redistributed, per platform

The distinction that matters is **bundled** (inside the artifact you
download, so MyTube redistributes it) versus **provided by the system or
fetched at runtime** (MyTube never redistributes it, and its licence
imposes nothing on this project's releases).

| Component | Android `.apk` | iOS (own devices) | Linux `.AppImage` / `.deb` | macOS `.dmg` | Windows `.msi` / `.zip` |
| --- | --- | --- | --- | --- | --- |
| yt-dlp | bundled | bundled, updated at runtime | fetched at runtime | fetched at runtime | fetched at runtime |
| Python runtime | bundled | bundled | — | — | — |
| ffmpeg | bundled | — | bundled | system package | fetched at runtime |
| libmpv | bundled | bundled | bundled | bundled | bundled |
| Flutter engine | bundled | bundled | bundled | bundled | bundled |

The iOS build is not distributed — it is built from source and installed
on the builder's own devices — so it carries no redistribution
obligations of its own. What it bundles is listed under *iOS* below.

The Linux artifacts bundle libmpv, the `ffmpeg` and `ffprobe` tools, and
the libraries those need, copied from the Ubuntu 24.04 packages of the
build runner by
[`bundle_linux_libs.sh`](scripts/bundle_linux_libs.sh). What the host
must match itself — glibc, GTK, the GL stack, ALSA — is left to it. Each
artifact carries a `bundled-libraries.txt` naming the Ubuntu package and
version every copied file came from; the corresponding source is
`apt-get source <package>=<version>` from the Ubuntu archive.

On desktop, yt-dlp is downloaded by the app into its own storage at
runtime ([`desktop_tools.dart`](lib/services/ytdlp/desktop_tools.dart)),
which is the user fetching it, not this project shipping it. On Windows
ffmpeg is fetched the same way, on first start.

So the redistribution obligations fall on **the Android APK** and **the
Linux artifacts** alike, and more lightly on the macOS dmg and the
Windows packages.

## Components and licences

### The reason this project is GPL-3.0

- **[youtubedl-android](https://github.com/yausername/youtubedl-android)**
  — GPL-3.0. Declared in the published POMs for all three artifacts used
  (`library`, `common`, `ffmpeg`, version 0.18.1). Packages yt-dlp and a
  Python runtime as Android native libraries, which is how yt-dlp runs on
  a phone at all — Android forbids exec'ing a downloaded binary.

### Downloading

- **[yt-dlp](https://github.com/yt-dlp/yt-dlp)** — The Unlicense (public
  domain). Bundled on Android via youtubedl-android; downloaded from
  yt-dlp's own GitHub releases at runtime on desktop.
- **Python** — Python Software Foundation License. Bundled on Android
  via youtubedl-android.
- **[ffmpeg](https://ffmpeg.org/)** — GPL-3.0-or-later as bundled on
  Android via youtubedl-android's `ffmpeg` artifact: FFmpeg 7.1, built by
  Termux with `--enable-gpl --enable-version3`, and linking x264 and x265
  (both GPL-2.0-or-later). No `--enable-nonfree`, so it is
  redistributable. Read from the configure line FFmpeg embeds in the
  APK's own `libffmpeg.so`; re-check it the same way when
  youtubedl-android is upgraded. (The FFmpeg inside libmpv is a
  separate, LGPL build — see *Playback*.)
  On Linux, Ubuntu 24.04's FFmpeg 6.1.1 is bundled, built with
  `--enable-gpl`: GPL-2.0-or-later. Its libraries serve libmpv as well.
  A system package on macOS. On Windows the app fetches it at runtime
  from [yt-dlp/FFmpeg-Builds](https://github.com/yt-dlp/FFmpeg-Builds)
  (the `win64-gpl-shared` build), so this project does not ship it.

### Playback

- **[media_kit](https://github.com/media-kit/media-kit)** — MIT. The Dart
  and platform glue only.
- **[mpv / libmpv](https://mpv.io/)** — LGPL-2.1-or-later on Android and
  macOS, GPL-2.0-or-later on Linux. media_kit does
  not ship libmpv in its own packages; it downloads prebuilt binaries at
  build time from
  [libmpv-android-video-build](https://github.com/media-kit/libmpv-android-video-build)
  (Android, the `default-*` variant) and bundles an `Mpv.framework` built
  by [libmpv-darwin-build](https://github.com/media-kit/libmpv-darwin-build)
  on macOS. Both are built with `-Dgpl=false`, and the FFmpeg libraries
  inside them with `--disable-gpl --enable-version3`, so that FFmpeg is
  LGPL-3.0-or-later. Linux bundles Ubuntu 24.04's `libmpv2` (mpv 0.37),
  which is built with mpv's default `gpl=true` and links the GPL FFmpeg
  above: GPL-2.0-or-later. Both GPL-2.0-or-later components can be
  combined under this project's GPL-3.0.
  On Windows, media_kit downloads a prebuilt `libmpv-2.dll` at build
  time from
  [libmpv-win32-video-build](https://github.com/media-kit/libmpv-win32-video-build)
  (release 2023-09-24). Read from the DLL itself, it is built with
  `-Dgpl=false` around FFmpeg n6.0 configured `--disable-gpl
  --enable-version3`: LGPL, as on Android and macOS.

### Flutter and Dart packages

- **[Flutter](https://flutter.dev/)** and the Dart SDK — BSD-3-Clause.
- **audio_service**, **audio_session**, **media_kit** — MIT. Copies of
  audio_service and audio_session are in
  [`third_party/audio_service`](third_party/audio_service/VENDORED.md) and
  [`third_party/audio_session`](third_party/audio_session/VENDORED.md).
- **qr_flutter** — BSD-3-Clause
- **qr** — BSD-3-Clause (Dart QR project authors)
- **lucide_icons** / [Lucide](https://lucide.dev/) — ISC
- **camera** — BSD-3-Clause, over AndroidX CameraX (Apache-2.0) on
  Android and AVFoundation on iOS. **zxing2** — BSD-3-Clause, a Dart
  port of ZXing that reads the QR codes. No Google Play services or ML
  Kit is bundled.
- The remaining pub dependencies — `wakelock_plus`, `package_info_plus`,
  `window_manager`, `connectivity_plus`, `path`, `path_provider`,
  `shared_preferences`, `http`, `url_launcher` — are MIT, BSD or
  Apache-2.0. See `pubspec.lock` for exact versions and each package's
  page on pub.dev for its licence.

### iOS

- **CPython** 3.14 — Python Software Foundation License — and its
  OpenSSL, libffi, SQLite, bzip2, xz and zstd, as built by
  [flet-dev/python-build](https://github.com/flet-dev/python-build).
- **[serious_python](https://github.com/flet-dev/serious-python)** and
  **dart_bridge** — Apache-2.0. An iOS-only copy of its darwin plugin is
  in [`third_party/serious_python_darwin`](third_party/serious_python_darwin/VENDORED.md).
- **yt-dlp** — The Unlicense. **[yt-dlp-ejs](https://github.com/yt-dlp/ejs)**
  — The Unlicense, bundling meriyah (ISC) and astring (MIT): the scripts
  that solve YouTube's player challenge, run on the system's
  JavaScriptCore. The approach comes from
  [FreeTube for iOS](https://github.com/leshkodev/freetube) (MIT).
- **[certifi](https://github.com/certifi/python-certifi)** — MPL-2.0, used
  unmodified: the CA bundle Python checks TLS against.
- libmpv as on macOS, via `media_kit_libs_ios_video` (LGPL build).

## What GPL-3.0 obliges

For the Android APK, which is where everything is bundled:

1. **The source must be available** to anyone who receives a binary.
   A public GitHub repository at the tagged release satisfies this, as
   long as the tag that built the APK is the tag that is published.
2. **The licence must travel with the binary.** The release page linking
   to this repository covers it; a licence notice in Settings → About
   would be better.
3. **Modifications must be marked**, which normal git history does.

The practical consequence for this project is small — it is already
open-source, built from a public tag by CI. The one rule worth
remembering: **do not add a dependency under a GPL-incompatible
licence**, and do not relicense this project to anything more permissive
while youtubedl-android is in the build.
