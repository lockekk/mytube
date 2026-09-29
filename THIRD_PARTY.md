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

| Component | Android `.apk` | Linux `.AppImage` / `.deb` | macOS `.dmg` |
| --- | --- | --- | --- |
| yt-dlp | bundled | fetched at runtime | fetched at runtime |
| Python runtime | bundled | — | — |
| ffmpeg | bundled | system package | system package |
| libmpv | bundled | system package | bundled |
| Flutter engine | bundled | bundled | bundled |

The Linux artifacts deliberately bundle neither libmpv nor ffmpeg:
[`create_appimage.sh`](scripts/create_appimage.sh) leaves libmpv to the
host, and [`create_deb.sh`](scripts/create_deb.sh) declares
`Depends: libmpv2 | libmpv1, ffmpeg`. On desktop, yt-dlp is downloaded
by the app into its own storage at runtime
([`desktop_tools.dart`](lib/services/ytdlp/desktop_tools.dart)), which is
the user fetching it, not this project shipping it.

So the redistribution obligations are concentrated in **the Android APK**,
and secondarily the macOS dmg.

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
  redistributable. A system package everywhere else. Read from the
  configure line FFmpeg embeds in the APK's own `libffmpeg.so`; re-check
  it the same way when youtubedl-android is upgraded. (The FFmpeg inside
  libmpv is a separate, LGPL build — see *Playback*.)

### Playback

- **[media_kit](https://github.com/media-kit/media-kit)** — MIT. The Dart
  and platform glue only.
- **[mpv / libmpv](https://mpv.io/)** — LGPL-2.1-or-later. media_kit does
  not ship libmpv in its own packages; it downloads prebuilt binaries at
  build time from
  [libmpv-android-video-build](https://github.com/media-kit/libmpv-android-video-build)
  (Android, the `default-*` variant) and bundles an `Mpv.framework` built
  by [libmpv-darwin-build](https://github.com/media-kit/libmpv-darwin-build)
  on macOS. Both are built with `-Dgpl=false`, and the FFmpeg libraries
  inside them with `--disable-gpl --enable-version3`, so that FFmpeg is
  LGPL-3.0-or-later. Linux links the system `libmpv2`.

### Flutter and Dart packages

- **[Flutter](https://flutter.dev/)** and the Dart SDK — BSD-3-Clause.
- **audio_service**, **media_kit** — MIT
- **qr_flutter** — BSD-3-Clause
- **qr** — BSD-3-Clause (Dart QR project authors)
- **lucide_icons** / [Lucide](https://lucide.dev/) — ISC
- The remaining pub dependencies — `audio_session`, `wakelock_plus`,
  `receive_sharing_intent`, `package_info_plus`, `window_manager`,
  `mobile_scanner`, `connectivity_plus`, `path`, `path_provider`,
  `shared_preferences`, `http`, `url_launcher` — are MIT, BSD or
  Apache-2.0. See `pubspec.lock` for exact versions and each package's
  page on pub.dev for its licence.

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
