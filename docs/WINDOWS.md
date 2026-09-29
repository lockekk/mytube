# Picking this up on Windows

A handoff note for adding Windows as a fourth platform. Nothing here has
been built or run yet — the Dart side was written with Windows in mind
from the start, but no `windows/` runner exists and no Windows machine
has ever compiled this. What follows is the plan, and the traps worth
knowing before the first build.

## State

| Area | Status |
| --- | --- |
| Dart platform branches for Windows | written, never executed |
| `windows/` runner directory | **absent — nothing to build yet** |
| libmpv for Windows | already a resolved dependency |
| Plugin gating for missing platforms | already correct, see below |
| ffmpeg on Windows | **unsolved, and the one real design decision** |
| Packaging (zip / installer) | not started |
| CI job | not started |

## What already works, without touching it

The desktop backend was written to cover Windows alongside Linux and
macOS, so most of the port is already in the tree:

- [desktop_tools.dart:21](../lib/services/ytdlp/desktop_tools.dart#L21) —
  `supported` includes Windows, so the whole child-process yt-dlp backend
  is live rather than falling through to the Android bridge.
- [desktop_tools.dart:77](../lib/services/ytdlp/desktop_tools.dart#L77)
  and [:123](../lib/services/ytdlp/desktop_tools.dart#L123) — tool names
  get an `.exe` suffix before anything looks for them.
- [desktop_tools.dart:164](../lib/services/ytdlp/desktop_tools.dart#L164) —
  `where` instead of `which` for the PATH lookup.
- [desktop_tools.dart:206](../lib/services/ytdlp/desktop_tools.dart#L206) —
  the `chmod +x` after a download is skipped, which would otherwise be a
  hard failure on a machine with no `chmod`.
- [desktop_tools.dart:236](../lib/services/ytdlp/desktop_tools.dart#L236) —
  the self-update downloads `yt-dlp.exe`, the right release asset.
- [main.dart:69](../lib/main.dart#L69) — the window sizing and the
  show/focus cycle run on Windows too. That cycle exists for a macOS
  bug, but it is harmless elsewhere and the window sizing is wanted.
- `media_kit_libs_windows_video` is already resolved in `pubspec.lock`,
  pulled in transitively by `media_kit_libs_video`. The libmpv DLLs ship
  with the build; there is nothing to install for playback.

## The plugin gaps are already handled — by the Linux port

Four dependencies have no Windows implementation: `audio_service`,
`audio_session`, `mobile_scanner` and `receive_sharing_intent`.

None of them needs new work, because **none of them supports Linux
either**, and the Linux build already had to cope:

| Plugin | Guarded at | Effect on Windows |
| --- | --- | --- |
| `audio_service` | [app_services.dart:304](../lib/services/core/app_services.dart#L304) — `if (!Platform.isAndroid) return;` | No media session. Desktop needs none; the process is not frozen when the window loses focus. |
| `audio_session` | no guard, but every call site is wrapped — `AudioFocus.take()`, `AudioRoute.watch()`, `AudioRoute.refresh()` all catch and log | No audio focus and no headphone-unplug detection, exactly as on Linux today. Playback is unaffected. |
| `mobile_scanner` | [queue_scan_page.dart:16](../lib/ui/transfer/queue_scan_page.dart#L16) — `queueScanSupported` | QR **scan-in** is hidden. |
| `receive_sharing_intent` | [share_intake.dart:32](../lib/services/share/share_intake.dart#L32) — `supported` | No share sheet, which Windows does not have anyway. The paste box is the intake. |

And the other half of the QR feature is already right:
[queue_qr_dialog.dart:18](../lib/ui/transfer/queue_qr_dialog.dart#L18)
gates on `!isAndroid && !isIOS`, so Windows **displays** a queue code for
a phone to scan. `qr` and `qr_flutter` are pure Dart. Handoff from
desktop to phone works; the reverse does not, same as Linux.

So: no feature gating to write. Check the UI once it runs, but expect it
to be correct.

## Step 1 — scaffold the runner

This can be done from the Linux box and committed, so the Windows
machine starts from a repo that already has a `windows/` directory:

```bash
flutter create --platforms=windows .
```

It only generates files; it does not need a Windows host or Visual
Studio. Review what it writes before committing — it can touch
`pubspec.yaml` and the other platform directories.

Then check `windows/runner/main.cpp` for the window title and
`windows/runner/resources/app_icon.ico` for the icon, and add
`windows/flutter/ephemeral/` to `.gitignore` alongside the Linux and
macOS entries that are already there.

## Step 2 — first build

On the Windows machine:

```
winget install Microsoft.VisualStudio.2022.Community --override ^
  "--add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended"
flutter doctor            # must report the Visual Studio toolchain OK
flutter pub get
flutter build windows --release
```

The result is a **directory**, not a single file:
`build\windows\x64\runner\Release\` holds `mytube.exe`, the Flutter DLLs,
the libmpv DLLs and a `data\` folder. All of it has to ship together.

`run_task.sh` is bash. It runs under Git Bash on Windows, so a `windows`
task alongside `appimage` and `deb` is the tidy option, reusing
`finalize`. If Git Bash turns out to be more trouble than it is worth,
do the build and zip inline in CI and leave the task runner alone.

## Step 3 — the ffmpeg question

**This is the decision to make; everything else is mechanical.**

Without ffmpeg, yt-dlp cannot merge the separate video and audio streams
YouTube serves above 360p. It falls back to a pre-merged stream that
YouTube often no longer offers at all, and the failure surfaces as
*"Requested format is not available"* — which points nowhere near
ffmpeg. This is exactly the trap
[`_wellKnownDirs`](../lib/services/ytdlp/desktop_tools.dart#L137) was
written to avoid on Linux and macOS.

On Windows that method returns an empty list, and correctly so — there
is no `/usr/local/bin` equivalent, and no package manager whose install
path can be assumed. Three ways out:

1. **Bundle `ffmpeg.exe` next to the app.** Drop it in the release zip
   and have `_locate` check the executable's own directory first. Adds
   roughly 80 MB to a download that is otherwise ~40 MB, but it is the
   only option where the app simply works on a clean machine. Check the
   licence of whichever build you ship — most Windows ffmpeg builds are
   GPL, which interacts with whatever licence the repo lands on.
2. **Manage it the way yt-dlp is managed.** Extend
   `installOrUpdateYtdlp()` to fetch an ffmpeg build into the same
   managed directory on first run. Keeps the download small; adds a
   first-run wait, and there is no single canonical ffmpeg release URL
   the way there is for yt-dlp, so you are picking a third-party build
   host and trusting it.
3. **Ask the user to install it** (`winget install Gyan.FFmpeg`) and
   detect it on PATH. Cheapest, and the existing PATH lookup already
   covers it — but a GUI app launched from the Start menu inherits a
   PATH that may not have it, which is the precise failure
   `_wellKnownDirs` exists to work around. If you go this way, add a
   Windows branch to `_wellKnownDirs` covering winget's shim directory
   (`%LOCALAPPDATA%\Microsoft\WinGet\Links`) and Chocolatey's
   (`C:\ProgramData\chocolatey\bin`).

Option 1 is the one that matches how the Android build already works —
it bundles its own ffmpeg — and it is what a non-technical Windows user
needs. Option 3 is the honest cheap start if you just want a build to
try.

Whichever you pick, Settings already surfaces yt-dlp/ffmpeg status, so
make sure the "ffmpeg missing" state reads sensibly on Windows rather
than telling someone to run `brew install`.

## Step 4 — verify on the machine

Things that cannot fail at build time and will only show up when run:

- **MAX_PATH.** The output template is
  [`%(title).200B [%(id)s].%(ext)s`](../lib/services/ytdlp/ytdlp_process_backend.dart#L328)
  under `getApplicationSupportDirectory()`, which on Windows is
  `%APPDATA%\<company>\<product>\`. That base is ~60–70 characters, plus
  200 bytes of title, plus ` [11-char-id].mp4` — comfortably past the
  260-character limit, and legacy MAX_PATH is still the default for many
  APIs. Expect this to bite. The fix is either a shorter cap on Windows
  (`%(title).120B`) or a download directory nearer the drive root. Do not
  rely on the long-paths registry setting being on.
- **Invalid filename characters.** yt-dlp sanitises for the host OS on
  its own, so `<>:"/\|?*` in a video title should be handled. Confirm it
  rather than assuming, since the app parses the path back out of
  `after_move:filepath`.
- **A console window flashing** each time yt-dlp is spawned. Dart's
  `Process.start` should suppress it, but this is a known rough edge for
  Flutter Windows apps shelling out to console programs. If a black box
  blinks on every download, that is what it is.
- **Playback.** libmpv ships as DLLs beside the exe; confirm video
  renders rather than showing a black frame, and confirm a second
  `Player` can be constructed — the macOS build needed
  [an explicit libmpv path](../lib/main.dart#L110) to avoid a
  double-load assertion, and it is worth knowing early whether Windows
  has an equivalent.
- **The window.** `window_manager` supports Windows, so the 1424×664
  sizing should apply. Check the minimum size and that the split view
  behaves.
- **Downloads surviving a restart**, i.e. that
  `getApplicationSupportDirectory()` is stable across launches and that
  nothing in the storage layer assumed a POSIX path separator.

## Step 5 — packaging

**A zip is enough to start**, and it is what the first release should
ship: zip the whole `build\windows\x64\runner\Release\` directory as
`MyTube_<version>_windows_x64.zip`, matching the naming `finalize`
already produces for the other platforms.

If you want a real installer later, **Inno Setup** is the low-friction
choice and the `msix` pub package is the option if you ever care about
the Microsoft Store. Neither is needed for a GitHub release.

**On signing: don't.** An unsigned exe triggers SmartScreen's *"Windows
protected your PC"* on first run, cleared with *More info → Run anyway*.
The alternative is a code-signing certificate (~$200–400/yr for OV, or
Azure Trusted Signing at ~$10/month), and **every one of them puts a
verified legal name in the certificate subject**, which is the same
privacy trade-off as the macOS Developer ID. Ship unsigned, document the
SmartScreen click, and revisit only if it becomes a real complaint.

## Step 6 — CI

Add a `windows` job to
[`release.yml`](../.github/workflows/release.yml) mirroring the `linux`
one. It needs no apt step — `windows-latest` already has Visual Studio
and the C++ toolchain:

```yaml
  windows:
    runs-on: windows-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v5
      - uses: subosito/flutter-action@v2
        with:
          flutter-version: ${{ env.FLUTTER_VERSION }}
          channel: stable
          cache: true
      - run: flutter pub get
      - run: flutter build windows --release
      # zip build\windows\x64\runner\Release into build/outputs
      - uses: actions/upload-artifact@v4
        with:
          name: release-windows
          path: build/outputs/*.zip
          if-no-files-found: error
```

Then add `windows` to the `publish` job's `needs:` list. Do the same in
[`ci.yml`](../.github/workflows/ci.yml) so the build stays honest between
releases.

One caution: `flutter build windows` is the slowest of the three desktop
builds and `windows-latest` runners are the slowest runners. Expect the
release workflow's wall-clock to roughly double.

## Suggested order

1. Scaffold `windows/` on Linux, commit, push. (Cheap, unblocks the rest.)
2. On Windows: build, run, and see how far it gets with ffmpeg installed
   by hand via winget — that answers most of Step 4 in one sitting.
3. Fix whatever Step 4 turns up, MAX_PATH first.
4. Decide the ffmpeg question with the evidence from step 2 in hand.
5. Zip + CI + a line in the README's install section.

## Ruled out already, do not re-investigate

- **Plugin gating.** Every plugin without Windows support is also
  without Linux support, and all four are already guarded. See the table
  above.
- **libmpv.** `media_kit_libs_windows_video` is already in
  `pubspec.lock`. Nothing to add to `pubspec.yaml`.
- **The share sheet.** Windows has no equivalent to Android's share
  intent. The paste box and the QR handoff are the intake, by design,
  not as a shortfall.
