// audio_session marks AudioDeviceType experimental, and there is no
// other way to ask what kind of thing the sound was going to. The whole
// feature rests on telling headphones from a speaker, so the warning is
// taken here rather than in the project's lint settings: if a future
// version changes the enum, this is the file to fix.
// ignore_for_file: experimental_member_use

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/audio_route.dart';

/// A Bluetooth headset, as Android reports it: a product name, a type,
/// and an id that is handed out fresh on every connection.
AudioDevice _device({
  required String id,
  required String name,
  AudioDeviceType type = AudioDeviceType.bluetoothA2dp,
  bool isOutput = true,
}) =>
    AudioDevice(
      id: id,
      name: name,
      isInput: !isOutput,
      isOutput: isOutput,
      type: type,
    );

AudioDevicesChangedEvent _gone(Set<AudioDevice> devices) =>
    AudioDevicesChangedEvent(devicesRemoved: devices);

AudioDevicesChangedEvent _back(Set<AudioDevice> devices) =>
    AudioDevicesChangedEvent(devicesAdded: devices);

void main() {
  late bool playing;
  late int pauses;
  late int resumes;
  late AudioRoute route;
  late Set<String> blocked;
  late List<String> seen;
  late int blockChanges;

  setUp(() {
    playing = true;
    pauses = 0;
    resumes = 0;
    blocked = <String>{};
    seen = <String>[];
    blockChanges = 0;
    route = AudioRoute(
      settle: Duration.zero,
      isBlocked: blocked.contains,
      noteDevice: seen.add,
      onBlockChanged: () => blockChanges++,
      onBlockedPlay: () async {
        playing = false;
        pauses++;
      },
      onUnplugged: () async {
        if (!playing) return false;
        playing = false;
        pauses++;
        return true;
      },
      onReplugged: () async {
        playing = true;
        resumes++;
      },
    );
  });

  tearDown(() => route.dispose());

  /// The settle delay is a real timer, even at zero.
  Future<void> settled() => Future<void>.delayed(Duration.zero);

  test('unplugging headphones pauses', () async {
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    expect(pauses, 1);
    expect(playing, isFalse);
  });

  test('the same headphones coming back resume it', () async {
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    // A reconnect is a new connection, so Android's id for it differs.
    // Matching on the id would mean never recognising anything.
    await route.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 1);
    expect(playing, isTrue);
  });

  test('different headphones do not', () async {
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    await route.onDevicesChanged(
        _back({_device(id: '8', name: 'Pixel Buds')}));
    await settled();
    expect(resumes, 0);
    expect(playing, isFalse);
  });

  test('the same name over a different connection does not', () async {
    // Wired and Bluetooth are two different devices however alike the
    // names are, and only one of them was unplugged.
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'Shared Name')}));
    await route.onDevicesChanged(_back({
      _device(
          id: '8', name: 'Shared Name', type: AudioDeviceType.wiredHeadphones)
    }));
    await settled();
    expect(resumes, 0);
  });

  test('the user taking charge stops the waiting', () async {
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    route.forget();
    await route.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 0);
  });

  test('plugging headphones into an idle app does not start it', () async {
    playing = false;
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    expect(pauses, 0);
    await route.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 0);
    expect(playing, isFalse);
  });

  test('the noisy broadcast pauses on its own, and the name still lands',
      () async {
    // The two signals are independent, and the broadcast usually wins
    // the race. The pause must not be asked for twice, and the device
    // that arrives second must still be the one waited for.
    route.onNoisy();
    await Future<void>.microtask(() {});
    expect(pauses, 1);
    await route.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    expect(pauses, 1, reason: 'already paused for this');
    await route.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 1);
  });

  test('a noisy broadcast alone stays paused', () async {
    // Nothing said what left, so nothing can be recognised coming back.
    // Staying paused is the honest answer; the play button is right
    // there.
    route.onNoisy();
    await Future<void>.microtask(() {});
    await route.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 0);
  });

  test('one headset leaves as several devices and returns as one',
      () async {
    // A Bluetooth headset is an A2DP sink and an SCO pair besides.
    await route.onDevicesChanged(_gone({
      _device(id: '7', name: 'WH-1000XM4'),
      _device(id: '8', name: 'WH-1000XM4', type: AudioDeviceType.bluetoothSco),
      _device(
          id: '9',
          name: 'WH-1000XM4',
          type: AudioDeviceType.bluetoothSco,
          isOutput: false),
    }));
    expect(pauses, 1, reason: 'one unplug, not three');
    await route.onDevicesChanged(
        _back({_device(id: '12', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 1);
  });

  group('earbuds that announce their own departure', () {
    // Recorded from a Pixel 9 and a pair of WF-1000XM5. The earbuds send
    // a media-key pause as they disconnect, and it lands a full 3.4
    // seconds before Android admits the device has gone:
    //
    //   13:46:04.241 [MediaSession] click(media) ... (playing=true)
    //   13:46:06.536 gone=bluetoothSco:WF-1000XM5(out)
    //   13:46:07.642 gone=bluetoothA2dp:WF-1000XM5(out)
    //   13:46:23.154 back=bluetoothA2dp:WF-1000XM5(out)
    //
    // So the unplug arrives with nothing left to pause. Taking that at
    // face value is what left it paused for good: the headphones
    // stopped it and nothing ever picked it up again.
    test('it still resumes when they come back', () async {
      route.noteSessionPause();
      playing = false;
      await route.onDevicesChanged(_gone({
        _device(id: '7', name: 'WF-1000XM5', type: AudioDeviceType.bluetoothSco)
      }));
      await route.onDevicesChanged(
          _gone({_device(id: '8', name: 'WF-1000XM5')}));
      await route.onDevicesChanged(
          _back({_device(id: '9', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 1);
      expect(playing, isTrue);
    });

    test('a pause that has nothing to do with the unplug does not', () async {
      // Long enough ago to be its own event: the user paused, walked
      // away, and unplugged later. Nothing is owed.
      route = AudioRoute(
        settle: Duration.zero,
        sessionPauseGrace: Duration.zero,
        isBlocked: blocked.contains,
        noteDevice: seen.add,
        onBlockChanged: () {},
        onBlockedPlay: () async {},
        onUnplugged: () async => false,
        onReplugged: () async => resumes++,
      );
      route.noteSessionPause();
      await route.onDevicesChanged(
          _gone({_device(id: '7', name: 'WF-1000XM5')}));
      await route.onDevicesChanged(
          _back({_device(id: '9', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 0);
    });

    test('the app button still wins over the headset key', () async {
      route.noteSessionPause();
      playing = false;
      await route.onDevicesChanged(
          _gone({_device(id: '7', name: 'WF-1000XM5')}));
      route.forget();
      await route.onDevicesChanged(
          _back({_device(id: '9', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 0);
    });
  });

  test('the speaker is not headphones', () async {
    await route.onDevicesChanged(_gone({
      _device(
          id: '2', name: 'speaker', type: AudioDeviceType.builtInSpeaker),
    }));
    expect(pauses, 0);
    expect(playing, isTrue);
  });

  group('a device the user has blocked', () {
    const car = 'Car Audio';

    setUp(() => blocked.add(car));

    test('is refused when it presses play on connecting', () async {
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      expect(route.allowsPlayFromKey(), isFalse);
    });

    test('is refused for as long as it stays connected', () async {
      // A finger on the dashboard looks exactly like the car's own play,
      // so neither counts: only the phone starts anything.
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      expect(route.allowsPlayFromKey(), isFalse);
      expect(route.allowsPlayFromKey(), isFalse);
      await route.onDevicesChanged(
          _gone({_device(id: '3', name: 'Car Audio')}));
      expect(route.allowsPlayFromKey(), isTrue);
    });

    test('is refused when the audio framework never mentioned it', () async {
      // Recorded from a Pixel 9 on 2026-11-07. Android had stopped the
      // foreground service of the paused app, and its device updates
      // stopped with it, so the only arrival came as the car left:
      //
      //   13:49:02 FOREGROUND_SERVICE_STOP
      //   13:59:47 ACL connected, car
      //   14:00:00.8 click(media), play let through
      //   14:03:51.35 ACL disconnected, car
      //   14:03:51.40 gone=EDIFIER MR5 back=Pioneer Navi
      await route.noteBluetooth(car, connected: true);
      expect(route.allowsPlayFromKey(), isFalse);
    });

    test('is refused when it was already connected at startup', () {
      // The car's own key starting the app: no change event ever comes.
      route.noteConnected({
        _device(id: '3', name: 'Car Audio'),
        _device(
            id: '2', name: 'speaker', type: AudioDeviceType.builtInSpeaker),
      });
      expect(route.allowsPlayFromKey(), isFalse);
    });

    test('stays blocked when something else becomes the output', () async {
      // Also from 2026-11-07: a speaker took the audio at 14:30:02 and
      // the car stayed connected until 14:30:27.
      await route.noteBluetooth(car, connected: true);
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      await route.onDevicesChanged(
          _gone({_device(id: '3', name: 'Car Audio')}));
      expect(route.blockedDeviceHere, isTrue);
      await route.noteBluetooth(car, connected: false);
      expect(route.blockedDeviceHere, isFalse);
    });

    test('a departure the audio framework missed is put right', () async {
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      await route.noteBluetooth(car, connected: false);
      expect(route.allowsPlayFromKey(), isTrue);
    });

    test('a late arrival as it leaves does not stick', () async {
      await route.noteBluetooth(car, connected: true);
      await route.noteBluetooth(car, connected: false);
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      await route.onDevicesChanged(
          _gone({_device(id: '3', name: 'Car Audio')}));
      expect(route.blockedDeviceHere, isFalse);
    });

    test('says when it comes and goes, once each', () async {
      await route.noteBluetooth(car, connected: true);
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      expect(blockChanges, 1);
      await route.noteBluetooth(car, connected: false);
      expect(blockChanges, 2);
    });

    test('is undone when the broadcast is what brings the news', () async {
      expect(route.allowsPlayFromKey(), isTrue);
      await route.noteBluetooth(car, connected: true);
      expect(pauses, 1);
    });

    test('stops any other headphones being resumed for', () async {
      await route.onDevicesChanged(
          _gone({_device(id: '7', name: 'WF-1000XM5')}));
      expect(pauses, 1);
      await route.noteBluetooth(car, connected: true);
      await route.onDevicesChanged(
          _back({_device(id: '8', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 0);
    });

    test('is undone when its play outran the news that it connected',
        () async {
      // The order the earbuds taught us to expect: the device's key
      // press arrives seconds before Android says the device is there.
      expect(route.allowsPlayFromKey(), isTrue);
      await route.onDevicesChanged(
          _back({_device(id: '3', name: 'Car Audio')}));
      expect(pauses, 1);
      expect(playing, isFalse);
    });

    test('is not resumed for, even when it is owed one', () async {
      await route.onDevicesChanged(
          _gone({_device(id: '3', name: 'Car Audio')}));
      expect(pauses, 1, reason: 'leaving the car still pauses');
      await route.onDevicesChanged(
          _back({_device(id: '4', name: 'Car Audio')}));
      await settled();
      expect(resumes, 0, reason: 'but coming back does not start it again');
    });

    test('leaves other devices alone', () async {
      await route.onDevicesChanged(
          _back({_device(id: '5', name: 'WF-1000XM5')}));
      expect(route.allowsPlayFromKey(), isTrue);
    });
  });

  test('ticking a device already connected blocks it at once', () async {
    await route.onDevicesChanged(
        _back({_device(id: '3', name: 'Car Audio')}));
    expect(route.allowsPlayFromKey(), isTrue);
    blocked.add('Car Audio');
    expect(route.allowsPlayFromKey(), isFalse);
  });

  test('one headset is one entry in the list, however it connects',
      () async {
    // The bug this exists for: a headset is an A2DP sink and an SCO
    // pair besides, so keying the list by connection listed the same
    // earbuds three times — and ticking one of them left the other two
    // free to start playback.
    await route.onDevicesChanged(_back({
      _device(id: '3', name: 'WF-1000XM5'),
      _device(id: '4', name: 'WF-1000XM5', type: AudioDeviceType.bluetoothSco),
    }));
    expect(seen.toSet(), {'WF-1000XM5'});
  });

  test('blocking a name blocks it over any connection', () async {
    blocked.add('Car Audio');
    // Arrives over SCO this time; it was A2DP that was ticked.
    await route.onDevicesChanged(_back({
      _device(id: '3', name: 'Car Audio', type: AudioDeviceType.bluetoothSco),
    }));
    expect(route.allowsPlayFromKey(), isFalse);
  });

  test('every bluetooth output that turns up is offered for blocking',
      () async {
    await route.onDevicesChanged(_back({
      _device(id: '3', name: 'Car Audio'),
      _device(id: '4', name: 'speaker', type: AudioDeviceType.builtInSpeaker),
      _device(id: '5', name: 'Mic', isOutput: false),
    }));
    expect(seen, ['Car Audio'],
        reason: 'a built-in speaker cannot press play, and an input is '
            'not something sound comes out of');
  });

  test('a route Android only reshuffles is not an unplug', () async {
    final device = _device(id: '7', name: 'WH-1000XM4');
    await route.onDevicesChanged(AudioDevicesChangedEvent(
      devicesRemoved: {device},
      devicesAdded: {device},
    ));
    expect(pauses, 0);
  });

  group('holding a finished item', () {
    // A car as Android reports it: one A2DP sink and an SCO pair besides.
    final carA2dp = _device(id: '3', name: 'Car Audio');
    final carSco = _device(
        id: '4', name: 'Car Audio', type: AudioDeviceType.bluetoothSco);
    final speaker = _device(
        id: '2', name: 'speaker', type: AudioDeviceType.builtInSpeaker);
    late int released;

    setUp(() => released = 0);

    test('holds while the car stays, and lets go when it leaves', () async {
      expect(route.holdFor({carA2dp, carSco, speaker}, () => released++),
          isTrue);
      await route.onDevicesChanged(_gone({carSco}));
      expect(released, 0,
          reason: 'half a headset dropping is not the car leaving');
      await route.onDevicesChanged(_gone({carA2dp}));
      expect(released, 1);
    });

    test('on the speaker there is nothing to hold for', () {
      expect(route.holdFor({speaker}, () => released++), isFalse);
      expect(released, 0);
    });

    test('a device connecting afterwards lets go at once', () async {
      route.holdFor({speaker}, () => released++);
      await route.onDevicesChanged(_back({carA2dp}));
      expect(released, 1,
          reason: 'a car connecting the next morning did not see it end');
    });

    test('so does one connecting beside the car', () async {
      route.holdFor({carA2dp}, () => released++);
      await route.onDevicesChanged(
          _back({_device(id: '9', name: 'WH-1000XM4')}));
      expect(released, 1);
    });

    test('a reshuffle of the held car does not let go', () async {
      route.holdFor({carA2dp}, () => released++);
      await route.onDevicesChanged(AudioDevicesChangedEvent(
        devicesRemoved: {carA2dp},
        devicesAdded: {carA2dp},
      ));
      expect(released, 0);
    });

    test('lets go once, and not at all once cancelled', () async {
      route.holdFor({carA2dp}, () => released++);
      await route.onDevicesChanged(_gone({carA2dp}));
      await route.onDevicesChanged(_back({carA2dp}));
      expect(released, 1);

      route.holdFor({carA2dp}, () => released++);
      route.cancelHold();
      await route.onDevicesChanged(_gone({carA2dp}));
      expect(released, 1);
    });
  });
}
