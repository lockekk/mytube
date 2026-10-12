# iPhone and iPad

MyTube is not on the App Store and never will be, and iOS installs
nothing else without a developer account. If you have one, build it
yourself and install it on your own devices:

```bash
./run_task.sh ios        # picks the connected or wireless device
```

It is signed with the team set in the Xcode project, so change
`DEVELOPMENT_TEAM` (and the `com.lockekk.mytube` bundle and app group
ids) to your own first. iOS 16 or newer, with Developer Mode on
(Settings → Privacy & Security) and left on, or the app will not open.

The build also needs `python3` on the Mac, to stage yt-dlp into the
app; `./run_task.sh ios` does that before every build.

## A device you cannot plug in

Register its UDID with your team on developer.apple.com, then:

```bash
./run_task.sh ios-ipa    # build/private/MyTube_<version>_ios_arm64.ipa
```

and drag the `.ipa` onto the device in Finder. It runs on the devices
registered when it was built, which the task lists, until the date it
prints — about a year; a new build then replaces it, data intact.

## How it differs from Android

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
