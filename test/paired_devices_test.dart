import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/paired_devices.dart';

void main() {
  List<String> namesIn(List<PairedDevice> devices) =>
      devices.map((d) => d.name).toList();

  test('one device bonded twice is one row', () {
    // Taken from a real phone: a pair of WF-1000XM5 holds a classic
    // bond and an LE Audio bond, and Android lists both. Two rows for
    // one pair of earbuds is the bug this prevents — and ticking one
    // of them would have left the other free to start playback.
    final merged = PairedDevices.merge(
      paired: const [
        PairedDevice(name: 'WF-1000XM5', kind: PairedKind.headphones),
        PairedDevice(name: 'WF-1000XM5', kind: PairedKind.other),
      ],
      seen: const ['WF-1000XM5'],
      blocked: const {},
    );
    expect(namesIn(merged), ['WF-1000XM5']);
    expect(merged.single.kind, PairedKind.headphones,
        reason: 'the entry that says what it is wins');
  });

  test('a kind arriving second replaces a nameless one', () {
    final merged = PairedDevices.merge(
      paired: const [
        PairedDevice(name: 'Car', kind: PairedKind.other),
        PairedDevice(name: 'Car', kind: PairedKind.car),
      ],
      seen: const [],
      blocked: const {},
    );
    expect(merged.single.kind, PairedKind.car);
  });

  test('devices only ever seen connect are offered too', () {
    // The fallback when the paired list is refused.
    final merged = PairedDevices.merge(
      paired: null,
      seen: const ['Car Audio', 'WF-1000XM5'],
      blocked: const {},
    );
    expect(namesIn(merged), ['Car Audio', 'WF-1000XM5']);
    expect(merged.first.kind, PairedKind.other);
  });

  test('a blocked device stays listed after it is unpaired', () {
    // Otherwise the block is stuck on for good, with nothing in the
    // list to explain why playback will not start.
    final merged = PairedDevices.merge(
      paired: const [PairedDevice(name: 'WF-1000XM5', kind: PairedKind.headphones)],
      seen: const [],
      blocked: const {'Old Car'},
    );
    expect(namesIn(merged), ['WF-1000XM5', 'Old Car']);
  });

  test('nothing anywhere is an empty list', () {
    expect(
      PairedDevices.merge(paired: const [], seen: const [], blocked: const {}),
      isEmpty,
    );
  });
}
