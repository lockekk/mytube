import 'dart:io';

import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../core/debug_logger.dart';

/// What a Bluetooth device says it is, so a list of names can be told
/// apart at a glance. The device itself knows, and "which of these is
/// the car" is the only question being asked of it.
enum PairedKind {
  car,
  handsfree,
  headphones,
  speaker,
  other;

  String get label => switch (this) {
        car => L10n.current.deviceCar,
        handsfree => L10n.current.deviceHandsfree,
        headphones => L10n.current.deviceHeadphones,
        speaker => L10n.current.deviceSpeaker,
        other => L10n.current.deviceOther,
      };

  static PairedKind fromName(String? name) =>
      values.firstWhere((k) => k.name == name, orElse: () => PairedKind.other);
}

class PairedDevice {
  const PairedDevice({required this.name, required this.kind});

  final String name;
  final PairedKind kind;
}

/// The phone's paired Bluetooth audio devices.
///
/// Android's audio framework reports only what is *connected*, which is
/// no use to someone at home deciding that the car must not start
/// playback. The bonded list is the only place a device that is
/// switched off exists.
///
/// Android only. Everywhere else this reports "not available" and the
/// caller falls back to the devices it has watched connect.
class PairedDevices {
  PairedDevices._();

  static const _tag = 'Bluetooth';
  static const _channel = MethodChannel('mytube/bluetooth');

  /// Its own channel, because it runs the other way and on an engine the
  /// activity may never have attached to: a car's key can start the app
  /// with no activity at all, and [_channel] only exists once there is one.
  static const _links = MethodChannel('mytube/bluetooth_links');

  /// Calls [changed] as Bluetooth devices connect and leave.
  ///
  /// Android only. Elsewhere nothing reports this, and the audio route's
  /// own device events are all there is.
  static void watchLinks(void Function(String name, bool connected) changed) {
    if (!Platform.isAndroid) return;
    _links.setMethodCallHandler((call) async {
      final link = call.arguments as Map<dynamic, dynamic>;
      changed('${link['name']}', link['connected'] == true);
    });
  }

  /// The list the settings screen offers, from every source there is.
  ///
  /// Deduplicated by name, which is the whole point of it. One pair of
  /// earbuds can be bonded twice over — a classic bond and an LE Audio
  /// one — and turns up again in [seen] as it connects. To the person
  /// ticking a box that is one pair of earbuds, so it is one row, and
  /// the row keeps whichever entry actually says what the device is.
  ///
  /// [blocked] is included even when nothing else knows the device.
  /// That matters more than it looks: a block made while a device was
  /// paired has to stay removable after it is unpaired, or it is stuck
  /// on for good with nothing in the list to explain it.
  static List<PairedDevice> merge({
    required List<PairedDevice>? paired,
    required Iterable<String> seen,
    required Iterable<String> blocked,
  }) {
    final devices = <PairedDevice>[];
    final at = <String, int>{};
    void add(PairedDevice device) {
      final index = at[device.name];
      if (index == null) {
        at[device.name] = devices.length;
        devices.add(device);
      } else if (devices[index].kind == PairedKind.other) {
        devices[index] = device;
      }
    }

    for (final device in paired ?? const <PairedDevice>[]) {
      add(device);
    }
    for (final name in [...seen, ...blocked]) {
      add(PairedDevice(name: name, kind: PairedKind.other));
    }
    return devices;
  }

  /// Asks the platform, prompting for the Nearby-devices permission if
  /// it has not been granted yet.
  ///
  /// Returns null when there is no answer to be had — another platform,
  /// a refused permission, a device with no Bluetooth at all. Null is
  /// not an empty list: one means "ask somewhere else", the other means
  /// "nothing is paired", and the settings screen says different things
  /// about them.
  static Future<List<PairedDevice>?> list() async {
    if (!Platform.isAndroid) return null;
    try {
      final reply = await _channel.invokeMapMethod<String, dynamic>('list');
      if (reply == null) return null;
      if (reply['granted'] != true) {
        DebugLogger.log(_tag, 'no permission for the paired list');
        return null;
      }
      final raw = (reply['devices'] as List<dynamic>? ?? const []);
      return [
        for (final entry in raw.cast<Map<dynamic, dynamic>>())
          PairedDevice(
            name: '${entry['name']}',
            kind: PairedKind.fromName(entry['kind'] as String?),
          ),
      ];
    } catch (e) {
      DebugLogger.log(_tag, 'could not read the paired list: $e');
      return null;
    }
  }
}
