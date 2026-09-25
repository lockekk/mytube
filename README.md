# MyTube

Share a video from YouTube, and MyTube downloads it and plays it back
offline — with the screen off if you want, and a sleep timer so it stops
on its own.

Runs on **Android**, **Linux** and **macOS**.

## What it does

- **Share to queue.** Hit Share in the YouTube app and pick MyTube. The
  link goes straight into the queue and starts downloading. You can also
  paste a link into the box at the top, and MyTube appears in Android's
  "open with" list for YouTube links.
- **Playlists and channels.** Share a playlist or a channel and MyTube
  reads what is in it, then asks before filling the queue — it tells you
  how many videos there are, and you can take all of them or just the
  first. Up to 200 at a time. Sharing one video *from* a playlist still
  queues only that video.
- **Real downloads.** Videos are fetched with yt-dlp, so you get the
  best video and audio streams available, merged into one file that
  plays without a network connection. Settings offers 720p or 360p
  instead when a smaller file matters more than the picture. MyTube
  keeps yt-dlp updated by itself, which is what keeps downloads working
  as YouTube changes.
- **Watch before it has downloaded.** Share a link and it starts playing
  in a second or two, streaming while the full-quality file downloads
  behind it. When the file lands MyTube swaps to it, keeping your place.
  Settings → Playback decides when: **Off**, **Wi-Fi only** (the
  default) or **Always**. With nothing playing, a link you add starts on
  its own; if something is already playing, it just downloads and waits
  its turn.
- **Video or audio.** Every item has a mode. Video keeps the picture;
  audio downloads just the sound, which is roughly a tenth of the size
  and perfect for talks, podcasts and music.
- **A download size per connection.** Settings → Downloader keeps one
  answer for Wi-Fi and another for mobile data. Wi-Fi starts at **Best**;
  mobile data starts at **Audio only**, so leaving the house does not
  quietly spend your allowance on pictures you did not ask for. Walk off
  Wi-Fi mid-download and MyTube parks the download, switches to the
  mobile-data setting and starts that item again — a half-fetched video
  stream is no use to an audio download. Anything already on disk is
  kept: a finished file is paid for, and re-fetching it would cost more
  than the setting saves. Set a mode on a row by hand and that row stops
  following the connection.
- **Play with the screen off.** In audio mode the screen can sleep and
  playback keeps going, with controls on the lock screen and in the
  notification shade. In video mode MyTube holds the screen awake so it
  doesn't dim on you mid-watch.
- **Sleep timer.** Four durations to pick from, and playback stops when
  the time runs out. Hold one to change it — anything from 1 to 90
  minutes, and it stays that way. You can add ten more minutes without
  restarting the countdown.
- **Manage the queue.** Drag items into the order you want, switch any
  item between video and audio, retry the ones that failed, and remove
  what you're done with. Each row carries a thin line: how far the
  download has got, and — on the row that is playing — how far in you
  are, which stays readable once the transport controls have hidden
  themselves. Drag the divider between the player and the
  queue to give either one more room.
- **Hand the queue to your phone.** The desktop app shows the queue as a
  QR code; MyTube on the phone reads it and takes the list on, either
  replacing what is queued, adding to the end, or jumping the line. A
  long queue becomes a few codes you step through with the arrows.
- **Reclaim space.** See exactly how much the downloads are using, clear
  leftovers from cancelled downloads, or delete everything at once —
  files and queue together, so the space stays reclaimed.

## Using it

**Add something.** Share a video to MyTube from YouTube, or paste its
link into the box at the top of the queue. New items go to the top and
downloads run one at a time from there, so the thing you just shared is
the one being fetched.

A playlist or channel link is read first, and MyTube asks before adding
anything: *Add all 47?*, or just the first video. Playlists keep their
own order in the queue rather than arriving newest-first.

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
in place of what is already queued — and then downloads them itself.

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

## Installing

Grab the APK from the
[releases page](https://github.com/lockekk/mytube/releases) and open it
on your phone. Android will ask you to allow installing from outside the
Play Store.

The APK is built for **arm64** phones, which is every Android phone made
in roughly the last decade.

MyTube is not on any app store, so it updates by downloading a newer APK
and installing it over the top. Your queue and downloads are kept.

## Keeping up with YouTube

YouTube changes how it serves video every few weeks, and a yt-dlp that
has fallen behind is the usual reason a download fails — often partway
through, with a "403 Forbidden".

MyTube checks for a newer yt-dlp each time it starts and installs one
when it finds it. **This happens independently of the app**: yt-dlp
updates itself into MyTube's own storage, so an old copy of MyTube can
still download from today's YouTube. You do not have to reinstall the
app to fix a broken download.

Settings → Downloader shows the version in use and whether it is
current, and has a **Check** button if you want to look right now. You
can turn the automatic update off there.

A download that fails is retried three times on its own, a few seconds
apart, and the row says so while it happens — most failures are a
dropped connection rather than anything you need to act on. If it still
fails, the row shows the actual error and a retry button; tapping it
buys another three automatic attempts. **Show error** in the row menu
gives the full text.

## Desktop

The Linux (x64) and macOS (Apple silicon) builds are the same app with
the same queue. They need `yt-dlp` and `ffmpeg` available — either on your `PATH`, or
installed by tapping **Install** under Settings → Downloader. Without
ffmpeg, downloads fall back to the best single pre-merged file, which is
lower quality than what YouTube actually offers.

## Building it yourself

```bash
flutter pub get
./run_task.sh            # lists the tasks
./run_task.sh linux      # run it
./run_task.sh apk        # release APK
```

Artifacts land in `build/outputs/`. Pushes to `main` build the same
things on CI; pushing a `v*` tag publishes them as a GitHub release.

- [docs/RELEASING.md](docs/RELEASING.md) — signing key setup, cutting a release
- [docs/MACOS.md](docs/MACOS.md) — picking the project up on a Mac

## Credits

Downloading is done by [yt-dlp](https://github.com/yt-dlp/yt-dlp). On
Android it runs through
[youtubedl-android](https://github.com/JunkFood02/youtubedl-android),
which packages yt-dlp and a Python runtime for the platform. Playback is
[media_kit](https://github.com/media-kit/media-kit) over libmpv.

Download only what you have the right to, and respect the terms of the
sites you download from.
