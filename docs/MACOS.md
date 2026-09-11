# Picking this up on macOS

A handoff note for continuing MyTube on a Mac. It began as a Linux →
macOS handover; a Mac session has since happened, so what follows is the
state after it.

## State

`main` and `0911` are the same commit and both are pushed. Either is
fine to work from.

| Area | Status |
| --- | --- |
| Dart analyze (`--fatal-infos`) | clean |
| Unit tests | 34/34 pass |
| Linux release build + run | verified |
| Linux `.deb` / AppImage | built and verified (15 MB / 19 MB) |
| Android APK build | verified, 66 MB, arm64-v8a only |
| APK signing | verified with `apksigner` |
| yt-dlp arguments + output parsing | verified against real downloads |
| yt-dlp self-update, desktop | verified — installed 2026.08.19 over a stale copy |
| yt-dlp self-update, Android | verified on device, after the fix below |
| Android app at runtime | verified on a Pixel 9 (Android 17) |
| Android downloads + playback | verified end to end, share sheet included |
| **macOS build** | **still never compiled** |
| **Release signing key on this Mac** | **absent — builds here are debug-signed** |
| GitHub Actions | written, first run only just triggered |

### The launch crash, and what was hiding behind it

**Resolved.** The app no longer dies on launch; confirmed on a Pixel 9
running Android 17, the same profile that used to close instantly. The
`Throwable` fix in the bridge was the right one — it just had never been
run on hardware. Startup failures are also no longer silent: `main()`
runs in a guarded zone and renders `lib/ui/startup_failure.dart` with
the exception and stack trace, and `MainActivity` guards the bridge
registration, which runs before any Dart.

Surviving the launch exposed a second failure the crash had been
masking, worth recording because it cannot show up as a build failure
and cost most of a session to find. R8 shrinks and obfuscates release
builds, and youtubedl-android ships no consumer rules, so nothing
protected what it reaches only by reflection. Commons Compress registers
its `ZipExtraField` implementations from a static initialiser by calling
`newInstance()`; R8 saw no direct instantiation, stripped the no-arg
constructors, and the registration threw *"class ... is not a concrete
class"* out of `YoutubeDL.init()`. The app started and every download
path was dead. `android/app/proguard-rules.pro` is what keeps it alive.

The same blindness applies to resources: `res/raw/keep.xml` exists
because audio_service resolves the notification icon by name at runtime,
which the resource shrinker cannot see.

Ruled out already, do not re-investigate: 16 KB page alignment (every
bundled library is `2**14` or better, checked with `objdump -p`), and
the merged manifest, which is correct.

Nothing here is macOS-specific — the whole Android bridge is irrelevant
on desktop, which uses the child-process backend instead.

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

## Behaviour that arrived after this doc was first written

- **yt-dlp updates itself.** Checked at startup against the newest
  release (cached to one lookup a day) and installed automatically
  unless switched off in Settings. On desktop the managed copy goes in
  `<app support>/tools/` and takes priority over `PATH`, so your
  Homebrew yt-dlp is shadowed, never overwritten. This matters: a stale
  yt-dlp is the usual cause of a download dying partway with HTTP 403.

  On Android this never once ran until it was fixed. The installed
  version there is not read from yt-dlp — youtubedl-android records one
  only after installing an update of its own, so the copy bundled in the
  APK reads back as null, and a version comparison cannot call null old.
  Unknown counted as current, so no update ran, so no version was ever
  recorded. `YtdlpStatus.needsUpdate` breaks that loop; `isOutdated`
  stays a plain version comparison.
- **The layout is responsive, not per-platform.** Player and queue sit
  side by side once the window is at least 720 logical px wide,
  stacked below that. A desktop window gets the side-by-side layout;
  narrow it and it stacks, which is the same code path a phone uses in
  portrait. Fullscreen is a *mode* of the player, not a route.
- **Fullscreen fills the app window, not the display.** There is no
  window_manager dependency, so it hides the app bar and queue rather
  than making the OS window fullscreen. If a real macOS fullscreen is
  wanted, that is the package to add.
- **The sleep timer is mobile-only** and hidden on desktop.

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
  main.dart                       guarded startup; shows failures, never dies silently
  models/queue_item.dart          queue entry, modes, persistence shape
  services/
    core/app_services.dart        boots and wires everything
    queue/download_manager.dart   the queue engine; one download at a time
    ytdlp/
      ytdlp_backend.dart          the interface both platforms implement
      ytdlp_process_backend.dart  desktop: spawns the yt-dlp binary
      ytdlp_android_backend.dart  Android: talks to the Kotlin bridge
      ytdlp_status.dart           version check + self-update
      ytdlp_release.dart          newest release lookup, cached daily
      desktop_tools.dart          finds/installs yt-dlp and ffmpeg
    playback/player_service.dart  media_kit wrapper, wakelock, auto-advance
    playback/mytube_audio_handler.dart  the Android media session
    playback/sleep_timer.dart     countdown, end-of-item, end-of-queue
    storage/storage_service.dart  where media lives, sizing, cache clearing
  ui/
    home/home_page.dart           responsive layout, fullscreen, lock
    home/split_view.dart          the draggable divider, both orientations
    player/player_pane.dart       the player; fullscreen is a mode, not a route
    startup_failure.dart          the "could not start" screen
android/app/src/main/kotlin/com/mytube/app/
  YtdlpPlugin.kt                  runs yt-dlp in-process via JNI
android/app/
  proguard-rules.pro              keeps what R8 cannot see being used
  src/main/res/raw/keep.xml       same, for the notification icon resource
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
- On the Kotlin side, catch `Throwable`, not `Exception`. The bridge
  loads native libraries, so `Error` subclasses are realistic, and an
  uncaught one on a background thread terminates the process rather
  than surfacing anywhere.
- Do not wrap a `const` widget in a `ListenableBuilder` and expect it to
  rebuild. A const instance is canonicalized, so the builder returns an
  identical widget, Flutter's diffing short-circuits, and the subtree
  never updates. This silently broke the mini-player. Widgets here
  subscribe to their own notifiers instead of trusting the caller.
