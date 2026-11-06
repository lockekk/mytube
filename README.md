<div align="center">

<img src="assets/app_icon_512.png" alt="MyTube" width="112">

# MyTube

**Share a YouTube video. Watch it offline.**

MyTube downloads what you share and plays it with no connection —
with the screen off if you like, and a sleep timer to stop it for you.
Free, no account, no ads, no tracking.

<a href="https://github.com/lockekk/mytube/releases/latest"><img src="https://img.shields.io/badge/Download-latest%20release-2EA44F?style=for-the-badge&logo=github&logoColor=white" alt="Download the latest release"></a>

[Install](#install) · [How to use](#how-to-use) · [Support](#support)

<a href="https://github.com/lockekk/mytube/releases/latest"><img src="https://img.shields.io/github/v/release/lockekk/mytube?style=flat-square&color=blue" alt="Latest release"></a>
<a href="https://github.com/lockekk/mytube/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/lockekk/mytube/ci.yml?branch=main&style=flat-square&label=build" alt="Build status"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="License: GPL-3.0"></a>
<img src="https://img.shields.io/badge/Flutter-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter">
<a href="https://ko-fi.com/lockekk"><img src="https://img.shields.io/badge/Ko--fi-Buy%20me%20a%20coffee-FF5E5B?style=flat-square&logo=kofi&logoColor=white" alt="Buy me a coffee on Ko-fi"></a>
<br>
<img src="https://img.shields.io/badge/Android-3DDC84?style=flat-square&logo=android&logoColor=white" alt="Android">
<img src="https://img.shields.io/badge/iOS-000000?style=flat-square&logo=apple&logoColor=white" alt="iOS">
<img src="https://img.shields.io/badge/Linux-FCC624?style=flat-square&logo=linux&logoColor=black" alt="Linux">
<img src="https://img.shields.io/badge/macOS-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS">
<img src="https://img.shields.io/badge/Windows-0078D4?style=flat-square&logo=windows&logoColor=white" alt="Windows">

</div>

<!--
Screenshots go here once there are some. Two or three: the queue with a
download running, the player, and the QR hand-off. A README for a phone
app that shows no phone is a hard sell.
-->

## Install

Pick the file for your device from the
**[latest release](https://github.com/lockekk/mytube/releases/latest)**.

| Device | File | Works on |
| --- | --- | --- |
| **Android** | `.apk` | Android 7 or newer |
| **Linux** | `.AppImage` or `.deb` | Ubuntu 24.04, Debian 13, Fedora 39 or newer (x64) |
| **Mac** | `.dmg` | Apple silicon, macOS 13 or newer |
| **Windows** | `.msi` or `.zip` | Windows 10 (version 1803) or newer, x64 |
| **iPhone, iPad** | — | Not downloadable; [build it yourself](docs/IOS.md) |

### Android

Open the `.apk`. If Android asks, let your browser install apps. If
Play Protect warns about an unknown developer, choose **Install
anyway** — it only means MyTube isn't on the Play Store.

To update, install the newer `.apk` over the old one. Your queue and
downloads stay. [Obtainium](https://github.com/ImranR98/Obtainium) can
tell you when there is one.

<details>
<summary>"App not installed", or checking the download</summary>

MyTube needs a 64-bit (arm64) phone, which is almost every phone sold
since about 2017. On an older or very cheap phone, "app not installed"
usually means a 32-bit processor, and there is no build for it.

Each release comes with a `SHA256SUMS.txt`, and every APK is signed
with the same key:

```bash
sha256sum -c SHA256SUMS.txt
apksigner verify --print-certs MyTube_*.apk
```

The certificate should read `CN=MyTube`, with this SHA-256 fingerprint:

```
57:8A:90:E9:3F:1B:3D:25:B2:5C:14:F0:71:26:F3:F4:
42:4B:71:A0:38:9D:89:7A:B2:B2:CF:1F:B4:3F:71:68
```

</details>

### Linux

- **AppImage:** `chmod +x MyTube_*.AppImage`, then run it.
- **.deb:** `sudo apt install ./MyTube_*.deb`

### Mac

1. Open the `.dmg` and drag MyTube to Applications.
2. Open Terminal and run this once. MyTube isn't signed by Apple, and
   without it macOS refuses to open the app, usually saying it is
   damaged:
   ```bash
   xattr -dr com.apple.quarantine /Applications/MyTube.app
   ```
   Do it again after installing a new version.
3. For the best video quality, install ffmpeg: `brew install ffmpeg`.

### Windows

- **`.msi`:** open it and follow the steps. MyTube goes in the Start
  menu and on the desktop.
- **`.zip`:** unzip it anywhere and run `mytube.exe` in the folder.
  Keep the folder together; MyTube needs every file in it.

MyTube isn't signed, so Windows may say *"Windows protected your PC"*
the first time. Choose **More info → Run anyway**.

The first time it starts, MyTube fetches yt-dlp and ffmpeg by itself,
about 100 MB, so the first download takes a little longer to begin.
There is nothing to install. If it can't (no connection, say), it tries
again the next time it starts; yt-dlp can also be installed from
**Settings → Downloader → Install**.

To update, open the newer `.msi`, or replace the folder with the newer
`.zip`. Your queue and downloads stay.

**On Linux or a Mac**, open **Settings → Downloader** and tap
**Install** the first time, to fetch yt-dlp, the downloader MyTube
uses. Phones already have it, and Windows fetches it by itself
(above).

## How to use

- **Add a video.** In the YouTube app, tap **Share → MyTube**. On a
  computer, paste the link into the box at the top. Playlists and
  channels work too; MyTube asks before adding them.
- **Watch right away.** On Wi-Fi, a new video starts playing in a
  second or two while it downloads.
- **Just listen.** Pick **Listen only** from a video's menu to download
  only the sound, about a tenth of the size. It keeps playing with the
  screen off.
- **Sleep timer.** Tap the moon at the top and pick how long.
- **Send a queue to your phone.** On the computer, tap the QR button.
  On the phone, tap the scan button and point it at the screen.
- **Save mobile data.** In Settings, pick a smaller download size for
  mobile data than for Wi-Fi.
- **Free up space.** Settings → Storage.

## If a download fails

It's usually because YouTube changed something. MyTube updates its
downloader by itself each time it starts, so you don't need a new
version of the app; to update right now, go to **Settings → Downloader
→ Check**.

Failed downloads are retried three times on their own. After that, tap
retry on the row, or **Show error** in its menu to see what went wrong.

## Support

MyTube is free, and stays free. If it's useful to you, you can buy me a
coffee — entirely optional, and it changes nothing about the app.

<a href="https://ko-fi.com/lockekk"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support MyTube on Ko-fi" height="30"></a>

## Building from source

```bash
flutter pub get
./run_task.sh            # lists every task
./run_task.sh run        # build and run it on this desktop
./run_task.sh apk        # release APK
```

On Windows, `run_task.bat` does the same for the Windows build. It
needs Visual Studio with *Desktop development with C++*, and CMake to
pack; with the [WiX Toolset](https://wixtoolset.org/) installed, the
pack includes the `.msi` too.

```bat
run_task.bat             :: lists every task
run_task.bat run         :: build and run it
run_task.bat pack        :: release .zip, and .msi with WiX
```

Artifacts land in `build/outputs/`. CI never starts on its own: run
from the Actions tab, it runs the analyzer and tests and builds the
packages, and run on a `v*` tag, the release workflow publishes
everything as a GitHub release.

- [docs/IOS.md](docs/IOS.md) — building for your own iPhone or iPad
- [docs/RELEASING.md](docs/RELEASING.md) — signing keys, cutting a release
- [docs/MACOS.md](docs/MACOS.md) — picking the project up on a Mac
- [docs/WINDOWS.md](docs/WINDOWS.md) — notes on the Windows port

## Credits and license

Downloading is done by [yt-dlp](https://github.com/yt-dlp/yt-dlp),
through [youtubedl-android](https://github.com/JunkFood02/youtubedl-android)
on Android. Playback is [media_kit](https://github.com/media-kit/media-kit)
over libmpv.

MyTube is [GPL-3.0](LICENSE); [THIRD_PARTY.md](THIRD_PARTY.md) lists
what each build bundles and under what terms. Download only what you
have the right to, and respect the terms of the sites you download from.
