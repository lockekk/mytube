import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/share/link_drop.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> dropped;
  late LinkDrop drop;

  /// What a runner sends when something is held over or let go on the
  /// window.
  Future<void> send(String method, [Object? arguments]) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'mytube/drop',
      const StandardMethodCodec()
          .encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
  }

  setUp(() {
    dropped = [];
    drop = LinkDrop(dropped.add)..start();
  });

  tearDown(() => drop.dispose());

  test('says when a link is held over the window, and when it leaves', () async {
    await send('hover', true);
    expect(drop.hovering.value, isTrue);
    await send('hover', false);
    expect(drop.hovering.value, isFalse);
    expect(dropped, isEmpty);
  });

  test('a drop hands over the text and ends the hover', () async {
    await send('hover', true);
    await send('drop', '  https://youtu.be/dQw4w9WgXcQ\n');
    expect(dropped, ['https://youtu.be/dQw4w9WgXcQ']);
    expect(drop.hovering.value, isFalse);
  });

  test('a drop with nothing in it adds nothing', () async {
    await send('drop', '   ');
    await send('drop');
    expect(dropped, isEmpty);
  });

  test('settle clears a hover whose leave never came', () async {
    await send('hover', true);
    drop.settle();
    expect(drop.hovering.value, isFalse);
  });
}
