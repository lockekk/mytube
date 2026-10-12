<div align="center">

<img src="assets/app_icon_512.png" alt="MyTube" width="112">

# MyTube

Share a video from YouTube, and MyTube downloads it and plays it back
offline — with the screen off if you want, and a sleep timer so it stops
on its own.

Runs on **Android**, **iOS**, **Linux** and **macOS**. Free, no account,
no ads, no tracking. Not on any app store.

**[Download](#get-it)** · [What it does](#what-it-does) · [Support](#support)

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

</div>

<!--
Screenshots go here once there are some. Two or three: the queue with a
download running, the player, and the QR hand-off. A README for a phone
app that shows no phone is a hard sell.
-->

## Get it

All downloads are on the
**[releases page](https://github.com/lockekk/mytube/releases/latest)**.

### Android

Download the `.apk` and open it. Android will ask you to allow
installing from outside the Play Store — that permission is granted to
the app you downloaded with, usually your browser.

Play Protect may then warn you about an app from an unknown developer.
That warning is about MyTube not being on the Play Store, not about
anything it found. Choose **Install anyway**.

Needs **Android 7.0 or newer**, on an **arm64** phone — virtually
everything sold since about 2017. If the install fails with *"app not
installed"* on an older or very cheap phone, a 32-bit CPU is the likely
reason, and there is no build for it.

MyTube is not on a store, so it does not update itself. Download a newer
APK and install it over the top; your queue and downloads are kept. If
you would like to be told when there is one,
[Obtainium](https://github.com/ImranR98/Obtainium) watches this releases
page for you.

**Checking what you downloaded.** Every release publishes a
`SHA256SUMS.txt`. Each APK is also signed with the same key every time,
so you can confirm a new one came from the same place as the last:

```bash
sha256sum -c SHA256SUMS.txt
apksigner verify --print-certs MyTube_*.apk
```

The signing certificate should read `CN=MyTube`, with this fingerprint:

```
SHA256: 57:8A:90:E9:3F:1B:3D:25:B2:5C:14:F0:71:26:F3:F4:
        42:4B:71:A0:38:9D:89:7A:B2:B2:CF:1F:B4:3F:71:68
```

### Linux

Two builds, both x64, and both carry their own libmpv and ffmpeg, so
there is nothing else to install. They need glibc 2.38 or newer:
Ubuntu 24.04, Debian 13, Fedora 39, or later.

- **`.AppImage`** — any of those distros. `chmod +x` it and run it.
- **`.deb`** — for Debian and Ubuntu. `sudo apt install ./MyTube_*.deb`

### macOS

Apple silicon only. Download the `.dmg`, open it, and drag MyTube to
Applications.

The app is **not signed with an Apple developer certificate**, so macOS
will refuse to open it the first time. This is expected, and it is a
one-time step:

1. Open MyTube from Applications. macOS blocks it.
2. Go to **System Settings → Privacy & Security**, scroll down, and
   click **Open Anyway** next to the message about MyTube.
3. Open it again and confirm.

On older versions of macOS, right-clicking the app and choosing **Open**
does the same thing in one step.

### iPhone and iPad

Not downloadable: MyTube is not on the App Store and never will be, and
iOS installs nothing else without a developer account. If you have one,
build it yourself and install it on your own devices:

```bash
./run_task.sh ios        # picks the connected or wireless device
```

It is signed with the team set in the Xcode project, so change
`DEVELOPMENT_TEAM` (and the `com.lockekk.mytube` bundle and app group
ids) to your own first. iOS 16 or newer, with Developer Mode on
(Settings → Privacy & Security) and left on, or the app will not open.

For a device you cannot plug in, register its UDID with your team on
developer.apple.com, then:

```bash
./run_task.sh ios-ipa    # build/private/MyTube_<version>_ios_arm64.ipa
```

and drag the `.ipa` onto the device in Finder. It runs on the devices
registered when it was built, which the task lists, until the date it
prints — about a year; a new build then replaces it, data intact.

iOS lets an app run no other program, so yt-dlp runs on a Python built
into the app, and it differs from Android in a few ways:

- **Downloads pause when you leave the app**, unless something is
  playing. iOS suspends it after about thirty seconds; the download
  picks up again when you come back.
- **A video is two files**, picture and sound, played together. There is
  no ffmpeg on iOS to merge them. Inside the app you will not notice.
- **H.264 is preferred** by default, up to 1080p, because iPhones decode
  it in hardware. Settings → Downloader turns that off.
- Links from sites that need ffmpeg (live streams, a few non-YouTube
  sites) fail, and volume matching works for YouTube links only.

### Windows

Not yet. The groundwork is in the code but no build exists —
[docs/WINDOWS.md](docs/WINDOWS.md) is the plan.

### One thing the desktop builds need

Linux and macOS need **`yt-dlp`** and **`ffmpeg`**. yt-dlp installs
itself — tap **Install** under Settings → Downloader, or have it on your
`PATH` already. ffmpeg you install yourself:

```bash
brew install ffmpeg        # macOS
sudo apt install ffmpeg    # Debian / Ubuntu
```

Without ffmpeg, downloads fall back to the best single pre-merged file,
which is lower quality than what YouTube actually offers. The Android
build needs neither — it carries its own.

## What it does

- **Share to queue.** Hit Share in the YouTube app and pick MyTube. The
  link goes into the queue and starts downloading. You can also paste a
  link, and MyTube appears in Android's "open with" list for YouTube
  links.
- **Playlists and channels.** Share one and MyTube reads what is in it,
  then asks before filling the queue — up to 200 at a time.
- **Real downloads.** Fetched with yt-dlp: the best video and audio
  streams available, merged into one file that plays with no network.
  720p or 360p instead when a smaller file matters more.
- **Watch before it has finished.** A shared link starts playing in a
  second or two, streaming while the full-quality file downloads behind
  it. When the file lands MyTube swaps to it, keeping your place.
- **Video or audio.** Audio mode downloads just the sound — roughly a
  tenth of the size, and right for talks, podcasts and music.
- **A download size per connection.** One setting for Wi-Fi, another for
  mobile data, so leaving the house doesn't quietly spend your allowance
  on pictures you didn't ask for.
- **Play with the screen off.** Audio keeps going with the screen asleep,
  with lock-screen and notification controls. Video holds the screen
  awake so it doesn't dim on you mid-watch.
- **Sleep timer.** Four durations, adjustable, and ten more minutes
  without restarting the countdown.
- **Manage the queue.** Reorder by dragging, switch any item between
  video and audio, retry what failed, remove what you're done with.
- **Hand the queue to your phone.** The desktop shows the queue as a QR
  code and the phone reads it — see below.
- **Reclaim space.** See what the downloads are using, clear leftovers,
  or delete everything at once.

## Using it

**Add something.** Share a video to MyTube from YouTube, or paste its
link into the box at the top of the queue. New items go to the top and
downloads run one at a time from there, so the thing you just shared is
the one being fetched.

A playlist or channel link is read first, and MyTube asks before adding
anything: *Add all 47?*, or just the first video. Playlists keep their
own order rather than arriving newest-first.

**Play it.** Tap any finished item; the player sits above the queue.
Part-watched items pick up where you left off, and reopening the app
comes back to the last thing you played, paused where it was.

**Listen instead of watch.** Pick **Listen only** from a queue row's
menu to switch that item to audio. If it hasn't downloaded yet, MyTube
fetches audio only. If you already have the video, the same control in
the player turns the picture off without downloading anything again —
that also stops the video decoder, so it stops costing you battery.

Switching an audio-only item back to video does need a fresh download,
since the video was never fetched. MyTube says so before it starts.

**Set a sleep timer.** Tap the moon in the top bar, pick a duration, and
playback stops when it expires. Hold a duration to change what it is.

**Move a queue to your phone.** Build the queue on the desktop, where
there is a keyboard to paste links into, then hit the QR button in the
top bar. Open MyTube on the phone, tap the scan button, and point it at
the screen. The phone asks where the videos should go — first, last, or
in place of what is already queued — and downloads them itself.

Only the links travel, so the phone fetches its own copies at its own
quality setting; nothing is copied between the devices. A QR code holds
about eighty videos, so a longer queue is split across several: the
phone says which one it still wants, and the arrows on the desktop step
through them. They can be scanned in any order.

**Free up space.** Settings → Storage shows what the downloads are using.
*Clear leftovers* removes files nothing in the queue points at.
*Delete downloads and queue* removes every file and empties the queue
with them — otherwise the entries go straight back to waiting and the
downloads you just deleted start again.

## When a download fails

YouTube changes how it serves video every few weeks, and a yt-dlp that
has fallen behind is the usual reason — often partway through, with a
"403 Forbidden".

MyTube checks for a newer yt-dlp each time it starts and installs one
when it finds it. **This happens independently of the app**: yt-dlp
updates itself into MyTube's own storage, so an old copy of MyTube can
still download from today's YouTube. You do not have to reinstall the
app to fix a broken download.

Settings → Downloader shows the version in use and whether it is
current, and has a **Check** button if you want to look right now. You
can turn the automatic update off there.

A failed download is retried three times on its own, a few seconds
apart, and the row says so while it happens — most failures are a
dropped connection rather than anything you need to act on. If it still
fails, the row shows the actual error and a retry button; tapping it
buys another three automatic attempts. **Show error** in the row menu
gives the full text.

## Support

MyTube is free, and stays free. If it has been useful to you, you can
buy me a coffee — entirely optional, and it changes nothing about the
app.

<a href="https://ko-fi.com/lockekk"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support MyTube on Ko-fi" height="30"></a>

## Building from source

The iOS build also needs `python3` on the Mac, to stage yt-dlp into the
app; `./run_task.sh ios` does that before every build.

```bash
flutter pub get
./run_task.sh            # lists every task
./run_task.sh linux      # run it
./run_task.sh apk        # release APK
```

Artifacts land in `build/outputs/`. Pushes to `main` build the same
things on CI; pushing a `v*` tag publishes them as a GitHub release.

- [docs/RELEASING.md](docs/RELEASING.md) — signing keys, cutting a release
- [docs/PUBLISHING.md](docs/PUBLISHING.md) — the go-public checklist
- [docs/MACOS.md](docs/MACOS.md) — picking the project up on a Mac
- [docs/WINDOWS.md](docs/WINDOWS.md) — the plan for a Windows build

## Credits

Downloading is done by [yt-dlp](https://github.com/yt-dlp/yt-dlp). On
Android it runs through
[youtubedl-android](https://github.com/JunkFood02/youtubedl-android),
which packages yt-dlp and a Python runtime for the platform. Playback is
[media_kit](https://github.com/media-kit/media-kit) over libmpv.

## License

[GPL-3.0](LICENSE). [THIRD_PARTY.md](THIRD_PARTY.md) lists what each
build bundles and under what terms.

Download only what you have the right to, and respect the terms of the
sites you download from.
