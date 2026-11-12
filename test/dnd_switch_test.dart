import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/dnd.dart';

void main() {
  late bool supported;
  late bool nativeOn;
  late bool access;
  late bool setWorks;

  /// Everything asked of the platform that changes something, in order.
  late List<String> said;
  late DndSwitch dnd;

  setUp(() {
    supported = true;
    nativeOn = false;
    access = true;
    setWorks = true;
    said = [];
    dnd = DndSwitch(
      supported: () async => supported,
      active: () async => nativeOn,
      ensureAccess: () async {
        said.add('ensureAccess');
        return access;
      },
      setActive: (on) async {
        said.add('setActive $on');
        if (setWorks) nativeOn = on;
        return setWorks;
      },
    );
  });

  test('hidden and off until the platform has answered', () async {
    expect(dnd.isSupported, isFalse);
    expect(dnd.isOn, isFalse);
    await dnd.refresh();
    expect(dnd.isSupported, isTrue);
  });

  test('an unsupported phone is never on, whatever it says', () async {
    supported = false;
    nativeOn = true;
    await dnd.refresh();
    expect(dnd.isSupported, isFalse);
    expect(dnd.isOn, isFalse);
  });

  test('toggles on and back off', () async {
    await dnd.refresh();
    expect(await dnd.toggle(), isTrue);
    expect(dnd.isOn, isTrue);
    expect(await dnd.toggle(), isTrue);
    expect(dnd.isOn, isFalse);
    // Access is only asked for on the way on.
    expect(said, ['ensureAccess', 'setActive true', 'setActive false']);
  });

  test('stays off when access is not given', () async {
    access = false;
    await dnd.refresh();
    expect(await dnd.toggle(), isFalse);
    expect(dnd.isOn, isFalse);
    expect(said, ['ensureAccess']);
  });

  test('stays as it was when the platform could not change it', () async {
    setWorks = false;
    await dnd.refresh();
    await dnd.toggle();
    expect(dnd.isOn, isFalse);
  });

  test('picks up the mode being ended from system settings', () async {
    await dnd.refresh();
    await dnd.toggle();
    expect(dnd.isOn, isTrue);
    nativeOn = false;
    var told = 0;
    dnd.addListener(() => told++);
    await dnd.refresh();
    expect(dnd.isOn, isFalse);
    expect(told, 1);
    // Nothing new, nothing said.
    await dnd.refresh();
    expect(told, 1);
  });
}
