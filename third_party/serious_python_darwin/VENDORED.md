# serious_python_darwin, iOS-only

A copy of [`serious_python_darwin`](https://pub.dev/packages/serious_python_darwin)
5.0.0 from [flet-dev/serious-python](https://github.com/flet-dev/serious-python),
Apache-2.0 (see `LICENSE`). It embeds CPython in the iOS app so yt-dlp can run
there — iOS lets an app run no other program. See
`lib/services/ytdlp/ytdlp_python_backend.dart` and `ios/python/`.

## Why a copy

The published package is the iOS **and macOS** implementation. Depending on it
directly would put a Python runtime into the macOS app, which has no use for
one: desktop MyTube runs the yt-dlp binary. A Flutter plugin cannot be limited
to some of the platforms it declares, so this copy declares only iOS.

## What changed

- `pubspec.yaml` — `platforms:` lists `ios` only; `implements: serious_python`
  is gone, since the umbrella package is not used.
- `darwin/serious_python_darwin.podspec` — the macOS half removed: no
  `prepare_macos.sh`, no `osx` frameworks or resources.
- `darwin/sync_site_packages.sh` — stages the app into `dist_ios` only, and
  fails loudly instead of falling through to the macOS branch.
- Removed: `prepare_macos.sh`, `linker_signatures.sh` (macOS only), and the
  Swift Package Manager path (`prepare_spm.sh`, `stage_spm.sh`,
  `Package.swift`), since this project builds with CocoaPods.

Everything else — the Dart class, the Swift plugin, `prepare_ios.sh`, the
xcframework scripts — is byte-for-byte upstream.

## Updating

Fetch the new version's archive from pub.dev, replace these files, and apply
the list above again. `python_versions.properties` decides which CPython
(currently 3.14.7) and dart_bridge are downloaded; `dist_ios/` is where they
land, and is not committed.
