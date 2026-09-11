# Picking this up on macOS

A handoff note for continuing MyTube on a Mac. Everything so far was
built and tested on Linux; this file says what is done, what is not, and
what to do first.

## State as of the last Linux session

| Area | Status |
| --- | --- |
| Dart analyze (`--fatal-infos`) | clean |
| Unit tests | 13/13 pass |
| Linux release build + launch | verified running |
| Android APK build | verified, 66 MB, arm64-v8a only |
| APK signing | verified with `apksigner` |
| yt-dlp arguments + output parsing | verified against a real download |
| **Android app at runtime** | **never run — no device was connected** |
| **macOS build** | **never compiled — no Mac was available** |
| GitHub Actions | written, never executed |
| Git | remote set, branch `main`, **0 commits** |

The two bold rows are the real unknowns. Everything else has been
exercised.

## First time on this Mac

```bash
# Toolchain
xcode-select --install          # or install Xcode from the App Store
sudo gem install cocoapods      # Flutter's macOS plugins are pods

# What the app shells out to
brew install yt-dlp ffmpeg

flutter --version               # should be 3.41.6 (CI is pinned to it)
flutter pub get
flutter doctor -v               # expect the macOS toolchain to be green
```

Then run it:

```bash
./run_task.sh macos
```

`macos/Podfile` does not exist yet — Flutter generates it on the first
macOS build. That is expected, not a missing file.

## What to check first

The desktop downloader spawns `yt-dlp` as a child process and parses its
stdout. That path is verified on Linux and the code is shared, so the
likely macOS failures are environmental rather than logical:

1. Does Settings → Downloader show a yt-dlp version? If not,
   `DesktopTools` could not find the binary — it looks at
   `$HOME/Library/Application Support/.../tools` first, then `PATH`.
   Note that a GUI app launched from Finder does not inherit a shell
   `PATH`, so Homebrew's `/opt/homebrew/bin` may be invisible. Launching
   from a terminal via `run_task.sh` does inherit it. If that bites,
   the fix belongs in `DesktopTools._onPath`.
2. Paste a link into the queue and confirm it downloads and plays.
3. Confirm merged output works — that needs ffmpeg. Without it the app
   silently falls back to a lower-quality single stream.

## macOS-specific things already done

- **Apple silicon only.** `macos/Runner/Configs/AppInfo.xcconfig` pins
  `ARCHS = arm64` and excludes `x86_64`. Bundle id is `com.mytube.app`.
- **App Sandbox is off.** Both `macos/Runner/Release.entitlements` and
  `DebugProfile.entitlements` deliberately omit
  `com.apple.security.app-sandbox`, and add
  `com.apple.security.network.client`.

  This is not an oversight. A sandboxed app cannot exec `yt-dlp` from
  Homebrew, and cannot write downloads outside its container — so the
  whole app fails. MyTube is distributed directly and never through the
  Mac App Store, so the sandbox costs everything and buys nothing.
  score-cut disables it in Release for the same reason. **If you ever
  re-enable it, downloads will stop working.**
- **No code signing is configured.** The build produces an unsigned
  `.app`. Running it locally is fine; handing it to anyone else means
  they must right-click → Open past Gatekeeper.

## Plugin support by platform

Worth knowing before chasing a "missing" feature on macOS:

| Plugin | Android | macOS | Linux |
| --- | --- | --- | --- |
| `media_kit_video` | yes | yes | yes |
| `wakelock_plus` | yes | yes | yes |
| `audio_service` | yes | yes | — |
| `receive_sharing_intent` | **yes** | **no** | **no** |

There is no share sheet on desktop, by design. `ShareIntake.supported`
returns false off mobile, and links are added by pasting instead.

`audio_service` does support macOS, but `AppServices._startAudioService`
only initialises it on Android — desktop processes are not frozen when
they lose focus, so nothing is gained. Wiring it up on macOS would add
Now Playing / media-key support if that is ever wanted.

## Building Android from this Mac

The signing key is not in git. Copy it across from the Linux machine,
then build normally:

```bash
mkdir -p ~/.secrets
scp you@linux-box:~/.secrets/mytube-release-keystore.jks ~/.secrets/
scp you@linux-box:path/to/mytube/android/key.properties android/

./run_task.sh apk
```

`key.properties` needs no edits — Gradle expands `$HOME`.

**Do not run `./run_task.sh keystore` here.** That mints a *different*
key, and APKs signed with it cannot update anything installed from the
Linux build. See [RELEASING.md](RELEASING.md).

## Repo map

```
lib/
  models/queue_item.dart          queue entry, modes, persistence shape
  services/
    core/app_services.dart        boots and wires everything
    queue/download_manager.dart   the queue engine; one download at a time
    ytdlp/
      ytdlp_backend.dart          the interface both platforms implement
      ytdlp_process_backend.dart  desktop: spawns the yt-dlp binary
      ytdlp_android_backend.dart  Android: talks to the Kotlin bridge
      desktop_tools.dart          finds/installs yt-dlp and ffmpeg
    playback/player_service.dart  media_kit wrapper, wakelock, auto-advance
    storage/storage_service.dart  where media lives, sizing, cache clearing
  ui/                             home (queue), player, settings
android/app/src/main/kotlin/com/mytube/app/
  YtdlpPlugin.kt                  runs yt-dlp in-process via JNI
```

The one structural thing to understand: **yt-dlp runs two completely
different ways.** Desktop spawns the real binary as a child process.
Android cannot — the platform forbids exec'ing a downloaded binary — so
it drives a Python runtime bundled in the APK over a Kotlin channel.
`YtdlpBackend` is the seam. Both build the same arguments and parse the
same printed metadata contract, so keep them in step when changing
either.

## Conventions carried over from score-cut

- **Always `--release`.** `run_task.sh` has no debug path.
- **Do not commit or push unless asked**, each time. There are 0 commits
  so far; that is deliberate, not an oversight.
- **No personal information in the repo.** It is private now but may be
  open-sourced. No emails, no home paths, no machine-specific config.
- Conventional Commits (`feat(scope):`, `fix(scope):`), with a trailing
  line naming the agent and model that wrote the commit.

## Known gotchas already hit

Recorded so they are not rediscovered:

- `receive_sharing_intent` is **pinned to 1.8.1**. 1.9.0 needs
  compileSdk 37 and a newer Kotlin Gradle DSL.
- Plugin subprojects that declare Java 8 while compiling Kotlin at 17
  break the build. `android/build.gradle.kts` forces both to 17 — and
  that block must be registered *before* the existing
  `evaluationDependsOn(":app")`, or Gradle rejects it as too late.
- `--target-platform android-arm64` only trims Flutter's own engine. The
  dependencies' native libraries are excluded separately, via
  `packaging.jniLibs.excludes` in `android/app/build.gradle.kts`. That
  is what takes the APK from 184 MB to 66 MB.
- youtubedl-android ships its Python and ffmpeg payloads as zips named
  `*.so`. They are listed in `keepDebugSymbols` so the NDK strip step
  leaves them alone.
