// audio_session marks AudioDeviceType experimental, and there is no
// other way to ask what kind of thing the sound was going to. The whole
// feature rests on telling headphones from a speaker, so the warning is
// taken here rather than in the project's lint settings: if a future
// version changes the enum, this is the file to fix.
// ignore_for_file: experimental_member_use

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/headphones.dart';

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
  late Headphones headphones;

  setUp(() {
    playing = true;
    pauses = 0;
    resumes = 0;
    headphones = Headphones(
      settle: Duration.zero,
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

  tearDown(() => headphones.dispose());

  /// The settle delay is a real timer, even at zero.
  Future<void> settled() => Future<void>.delayed(Duration.zero);

  test('unplugging headphones pauses', () async {
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    expect(pauses, 1);
    expect(playing, isFalse);
  });

  test('the same headphones coming back resume it', () async {
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    // A reconnect is a new connection, so Android's id for it differs.
    // Matching on the id would mean never recognising anything.
    await headphones.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 1);
    expect(playing, isTrue);
  });

  test('different headphones do not', () async {
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    await headphones.onDevicesChanged(
        _back({_device(id: '8', name: 'Pixel Buds')}));
    await settled();
    expect(resumes, 0);
    expect(playing, isFalse);
  });

  test('the same name over a different connection does not', () async {
    // Wired and Bluetooth are two different devices however alike the
    // names are, and only one of them was unplugged.
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'Shared Name')}));
    await headphones.onDevicesChanged(_back({
      _device(
          id: '8', name: 'Shared Name', type: AudioDeviceType.wiredHeadphones)
    }));
    await settled();
    expect(resumes, 0);
  });

  test('the user taking charge stops the waiting', () async {
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    headphones.forget();
    await headphones.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 0);
  });

  test('plugging headphones into an idle app does not start it', () async {
    playing = false;
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    expect(pauses, 0);
    await headphones.onDevicesChanged(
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
    headphones.onNoisy();
    await Future<void>.microtask(() {});
    expect(pauses, 1);
    await headphones.onDevicesChanged(
        _gone({_device(id: '7', name: 'WH-1000XM4')}));
    expect(pauses, 1, reason: 'already paused for this');
    await headphones.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 1);
  });

  test('a noisy broadcast alone stays paused', () async {
    // Nothing said what left, so nothing can be recognised coming back.
    // Staying paused is the honest answer; the play button is right
    // there.
    headphones.onNoisy();
    await Future<void>.microtask(() {});
    await headphones.onDevicesChanged(
        _back({_device(id: '11', name: 'WH-1000XM4')}));
    await settled();
    expect(resumes, 0);
  });

  test('one headset leaves as several devices and returns as one',
      () async {
    // A Bluetooth headset is an A2DP sink and an SCO pair besides.
    await headphones.onDevicesChanged(_gone({
      _device(id: '7', name: 'WH-1000XM4'),
      _device(id: '8', name: 'WH-1000XM4', type: AudioDeviceType.bluetoothSco),
      _device(
          id: '9',
          name: 'WH-1000XM4',
          type: AudioDeviceType.bluetoothSco,
          isOutput: false),
    }));
    expect(pauses, 1, reason: 'one unplug, not three');
    await headphones.onDevicesChanged(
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
      headphones.noteSessionPause();
      playing = false;
      await headphones.onDevicesChanged(_gone({
        _device(id: '7', name: 'WF-1000XM5', type: AudioDeviceType.bluetoothSco)
      }));
      await headphones.onDevicesChanged(
          _gone({_device(id: '8', name: 'WF-1000XM5')}));
      await headphones.onDevicesChanged(
          _back({_device(id: '9', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 1);
      expect(playing, isTrue);
    });

    test('a pause that has nothing to do with the unplug does not', () async {
      // Long enough ago to be its own event: the user paused, walked
      // away, and unplugged later. Nothing is owed.
      headphones = Headphones(
        settle: Duration.zero,
        sessionPauseGrace: Duration.zero,
        onUnplugged: () async => false,
        onReplugged: () async => resumes++,
      );
      headphones.noteSessionPause();
      await headphones.onDevicesChanged(
          _gone({_device(id: '7', name: 'WF-1000XM5')}));
      await headphones.onDevicesChanged(
          _back({_device(id: '9', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 0);
    });

    test('the app button still wins over the headset key', () async {
      headphones.noteSessionPause();
      playing = false;
      await headphones.onDevicesChanged(
          _gone({_device(id: '7', name: 'WF-1000XM5')}));
      headphones.forget();
      await headphones.onDevicesChanged(
          _back({_device(id: '9', name: 'WF-1000XM5')}));
      await settled();
      expect(resumes, 0);
    });
  });

  test('the speaker is not headphones', () async {
    await headphones.onDevicesChanged(_gone({
      _device(
          id: '2', name: 'speaker', type: AudioDeviceType.builtInSpeaker),
    }));
    expect(pauses, 0);
    expect(playing, isTrue);
  });

  test('a route Android only reshuffles is not an unplug', () async {
    final device = _device(id: '7', name: 'WH-1000XM4');
    await headphones.onDevicesChanged(AudioDevicesChangedEvent(
      devicesRemoved: {device},
      devicesAdded: {device},
    ));
    expect(pauses, 0);
  });
}
