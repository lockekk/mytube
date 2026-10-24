# audio_session, with a macOS build warning fixed

A copy of [`audio_session`](https://pub.dev/packages/audio_session) 0.2.4
from [ryanheise/audio_session](https://github.com/ryanheise/audio_session),
MIT (see `LICENSE`). It asks Android and iOS for the audio focus — see
`lib/services/playback/audio_focus.dart` — and the vendored audio_service
depends on it too.

## Why a copy

One line. The macOS plugin registers itself with a bare
`[[AudioSessionPlugin alloc] initWithRegistrar:registrar];`, and clang warns
that the expression's result is unused on every macOS build. Flutter builds
the plugin as a Swift package of its own, so the app has no way to pass it a
flag that would quiet the warning; only the source can.

## What changed

- `macos/audio_session/Sources/audio_session/AudioSessionPlugin.m` — that line
  casts its result to `(void)`. Nothing else changes: the new plugin keeps
  itself alive by adding itself to the static `plugins` array, as before.
- Removed: `example/`, `bak/` (a stray copy of an old `build.gradle`), and
  `android/gradle/wrapper/gradle-wrapper.jar`, which only a standalone build of
  the plugin would use.

Everything else is byte-for-byte upstream.

## Updating

Fetch the new version's archive from pub.dev and replace these files. If
upstream has fixed the line itself, delete this copy and go back to the
pub.dev package in `pubspec.yaml`, removing the override as well.
