import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/dnd.dart';

void main() {
  late bool phoneQuiet;
  late DndStatus dnd;

  setUp(() {
    phoneQuiet = false;
    dnd = DndStatus(
      active: () async => phoneQuiet,
      openSettings: () async => true,
    );
  });

  test('off until the platform has answered', () async {
    phoneQuiet = true;
    expect(dnd.isOn, isFalse);
    await dnd.refresh();
    expect(dnd.isOn, isTrue);
  });

  test('follows the phone, and says so only when it changes', () async {
    var told = 0;
    dnd.addListener(() => told++);
    await dnd.refresh();
    expect(told, 0);
    phoneQuiet = true;
    await dnd.refresh();
    expect(dnd.isOn, isTrue);
    expect(told, 1);
    await dnd.refresh();
    expect(told, 1);
    phoneQuiet = false;
    await dnd.refresh();
    expect(dnd.isOn, isFalse);
    expect(told, 2);
  });
}
