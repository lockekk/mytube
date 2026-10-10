# audio_service, with Android's foreground and wake lock fixed

A copy of [`audio_service`](https://pub.dev/packages/audio_service) 0.18.19
from [ryanheise/audio_service](https://github.com/ryanheise/audio_service),
MIT (see `LICENSE`). It runs the media session: the Android foreground
service and notification, and the iOS lock screen and Control Center.

## Why a copy

Two fixes, both on Android, both in `AudioService.java`.

**A stop that stops.** `AudioService.stop()` deactivates the session and calls
`stopSelf()`, and leaves the foreground only in `onDestroy()`. The plugin
keeps the service bound for as long as the app is attached, so `stopSelf()`
does not destroy it, and Android will not cancel a foreground service's own
notification. After a stop -- the notification's Stop button, or the app
going idle at the end of the queue -- the notification stayed up, and so did
the partial wake lock taken when playback started.

MyTube sets `androidStopForegroundOnPause: false` (see
`lib/services/core/app_services.dart`), so `stop()` is the only way out of
the foreground. The end of the queue has to use it: that is when the app
empties the session so a car stereo connecting later has no title to show,
and an emptied session left in the foreground shows a notification with
nothing in it.

**No wake lock while paused.** The same setting means a pause never leaves
the foreground either, and upstream releases the wake lock only when it
does. A paused app held the lock for as long as the service lived.

## What changed

- `android/src/main/java/com/ryanheise/audioservice/AudioService.java` --
  `stop()` also calls `ServiceCompat.stopForeground(this,
  STOP_FOREGROUND_REMOVE)`, clears `notificationCreated` (so an update
  already queued by `setMetadata()` cannot post the notification again), and
  releases the wake lock. `enterPlayingState()` restores all three when
  playback starts again.
- `exitPlayingState()` releases the wake lock on every pause. Upstream
  releases it only on leaving the foreground, which MyTube never does on a
  pause (`androidStopForegroundOnPause: false`), so a paused app kept the
  phone out of its low-power states with nothing playing. The foreground
  service is what keeps a paused app alive; `enterPlayingState()` takes the
  lock again on play.
- Removed: `example/`.

Everything else is byte-for-byte upstream.

## Updating

Fetch the new version's archive from pub.dev, replace these files, and check
whether upstream now leaves the foreground in `stop()` and releases the wake
lock on a pause. Apply whichever of the changes above it still lacks.
