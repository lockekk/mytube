import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/share/queue_code.dart';
import 'package:qr/qr.dart';

/// A distinct, valid-looking 11-character YouTube id for index [i].
String id(int i) => 'vid${i.toString().padLeft(8, '0')}';

List<String> watchUrls(int count) =>
    [for (var i = 0; i < count; i++) 'https://www.youtube.com/watch?v=${id(i)}'];

/// The version the encoder would have to reach for [payload].
int versionOf(String payload) =>
    QrCode.fromData(data: payload, errorCorrectLevel: QrErrorCorrectLevel.M)
        .typeNumber;

/// Scans [codes] in the given order and returns what came out.
QueueCodeScan scan(Iterable<String> codes) {
  final scan = QueueCodeScan();
  for (final code in codes) {
    final part = QueueCode.decode(code);
    if (part != null) scan.add(part);
  }
  return scan;
}

void main() {
  group('encode', () {
    test('an empty queue produces no codes at all', () {
      expect(QueueCode.encode(const []), isEmpty);
    });

    test('a short queue fits in one code', () {
      final codes = QueueCode.encode(watchUrls(5));
      expect(codes, hasLength(1));
      expect(codes.single, startsWith('${QueueCode.marker} '));
      expect(codes.single, contains(' 1/1 '));
    });

    test('a watch URL travels as its bare id', () {
      final code = QueueCode.encode(
        ['https://www.youtube.com/watch?v=jNQXAC9IVRw'],
      ).single;

      // The point of the whole format: four times as many videos per
      // code as spelling the URL out would give.
      expect(code, endsWith(' jNQXAC9IVRw'));
      expect(code, isNot(contains('youtube.com')));
    });

    test('every shape of YouTube link reduces to the same id', () {
      for (final url in [
        'https://youtu.be/jNQXAC9IVRw',
        'https://www.youtube.com/watch?v=jNQXAC9IVRw&list=PL123',
        'https://m.youtube.com/shorts/jNQXAC9IVRw',
        'https://music.youtube.com/watch?v=jNQXAC9IVRw',
      ]) {
        expect(QueueCode.encode([url]).single, endsWith(' jNQXAC9IVRw'),
            reason: url);
      }
    });

    test('a non-YouTube link is carried whole, having no short form', () {
      const url = 'https://vimeo.com/123456789';
      expect(QueueCode.encode([url]).single, endsWith(' $url'));
    });

    test('no code is denser than the scannable ceiling', () {
      // The reason the queue is split at all. Left to itself the encoder
      // would happily produce a version 40 code that no phone can read
      // off a screen.
      for (final code in QueueCode.encode(watchUrls(500))) {
        expect(versionOf(code), lessThanOrEqualTo(QueueCode.maxVersion));
      }
    });

    test('a long queue is split across numbered codes', () {
      final codes = QueueCode.encode(watchUrls(250));
      expect(codes.length, greaterThan(1));
      for (var i = 0; i < codes.length; i++) {
        expect(codes[i], contains(' ${i + 1}/${codes.length} '));
      }
    });

    test('the split is not so eager that a queue fragments needlessly', () {
      // Guards the capacity itself, not just the mechanism: a queue this
      // size is one code or the packing has regressed.
      expect(QueueCode.encode(watchUrls(60)), hasLength(1));
    });

    test('the same queue always produces the same codes', () {
      // So closing the dialog half way through a scan and opening it
      // again picks up where it left off rather than starting over.
      expect(QueueCode.encode(watchUrls(120)),
          equals(QueueCode.encode(watchUrls(120))));
    });

    test('a different queue is fingerprinted differently', () {
      final one = QueueCode.decode(QueueCode.encode(watchUrls(3)).single)!;
      final other = QueueCode.decode(QueueCode.encode(watchUrls(4)).single)!;
      expect(one.fingerprint, isNot(other.fingerprint));
    });

    test('a URL too long for any code is skipped, not fatal', () {
      final codes = QueueCode.encode([
        'https://example.com/${'x' * 3000}',
        'https://www.youtube.com/watch?v=jNQXAC9IVRw',
      ]);
      expect(scan(codes).urls,
          equals(['https://www.youtube.com/watch?v=jNQXAC9IVRw']));
    });
  });

  group('decode', () {
    test('rejects a QR code that is not ours', () {
      // The camera reads whatever is in front of it, so this is the
      // common case rather than an error.
      for (final text in [
        'https://example.com',
        '',
        'mytube/q1',
        'mytube/q2 abcd 1/1 jNQXAC9IVRw',
        'mytube/q1 abcd 1of1 jNQXAC9IVRw',
        'mytube/q1 abcd 0/2 jNQXAC9IVRw',
        'mytube/q1 abcd 3/2 jNQXAC9IVRw',
      ]) {
        expect(QueueCode.decode(text), isNull, reason: text);
      }
    });

    test('an id is expanded back to a canonical watch URL', () {
      final part = QueueCode.decode('${QueueCode.marker} abcd 1/1 jNQXAC9IVRw')!;
      expect(part.urls, equals(['https://www.youtube.com/watch?v=jNQXAC9IVRw']));
      expect(part.part, 1);
      expect(part.total, 1);
      expect(part.fingerprint, 'abcd');
    });

    test('a token that is neither an id nor a URL is dropped', () {
      final part = QueueCode.decode(
          '${QueueCode.marker} abcd 1/1 jNQXAC9IVRw nonsense')!;
      expect(part.urls, hasLength(1));
    });
  });

  group('round trip', () {
    test('a queue comes out of the codes as it went in', () {
      final urls = watchUrls(200);
      expect(scan(QueueCode.encode(urls)).urls, equals(urls));
    });

    test('mixed YouTube and other links keep their order', () {
      final urls = [
        'https://www.youtube.com/watch?v=${id(0)}',
        'https://vimeo.com/123456789',
        'https://www.youtube.com/watch?v=${id(1)}',
      ];
      expect(scan(QueueCode.encode(urls)).urls, equals(urls));
    });

    test('a non-canonical link arrives canonicalised', () {
      // Which is what the queue would have stored anyway, so scanning a
      // queue twice cannot produce two rows for one video.
      expect(
        scan(QueueCode.encode(['https://youtu.be/jNQXAC9IVRw?si=abc'])).urls,
        equals(['https://www.youtube.com/watch?v=jNQXAC9IVRw']),
      );
    });
  });

  group('QueueCodeScan', () {
    final codes = QueueCode.encode(watchUrls(200));

    setUp(() => expect(codes.length, greaterThan(2),
        reason: 'the multi-part cases below need a queue that actually splits'));

    test('reports what is still missing while it collects', () {
      final scan = QueueCodeScan();
      expect(scan.isEmpty, isTrue);
      expect(scan.isComplete, isFalse);

      scan.add(QueueCode.decode(codes.first)!);
      expect(scan.scanned, 1);
      expect(scan.total, codes.length);
      expect(scan.isComplete, isFalse);
      expect(scan.missing, equals([for (var i = 2; i <= codes.length; i++) i]));
    });

    test('re-reading the same code changes nothing', () {
      // The camera reads the code in front of it several times a second.
      final scan = QueueCodeScan();
      expect(scan.add(QueueCode.decode(codes.first)!), isTrue);
      expect(scan.add(QueueCode.decode(codes.first)!), isFalse);
      expect(scan.scanned, 1);
    });

    test('codes scanned out of order still assemble in queue order', () {
      expect(scan(codes.reversed).urls, equals(watchUrls(200)));
    });

    test('a code from a different queue starts the collection over', () {
      final other = QueueCode.encode(watchUrls(150));
      final scan = QueueCodeScan()
        ..add(QueueCode.decode(codes.first)!)
        ..add(QueueCode.decode(codes[1])!);
      expect(scan.scanned, 2);

      scan.add(QueueCode.decode(other.first)!);
      expect(scan.scanned, 1);
      expect(scan.total, other.length);
    });

    test('reset empties it', () {
      final scan = QueueCodeScan()..add(QueueCode.decode(codes.first)!);
      scan.reset();
      expect(scan.isEmpty, isTrue);
      expect(scan.total, 0);
      expect(scan.urls, isEmpty);
    });
  });
}
