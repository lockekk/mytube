import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/share/qr_reader.dart';
import 'package:mytube/services/share/queue_code.dart';
import 'package:qr/qr.dart';

const width = 1920;
const height = 1080;

/// Rows padded past the picture, as camera planes often are.
const stride = 1984;

/// [text] as a phone camera sees it on a screen: tilted, soft and noisy,
/// [modulePx] pixels to a module.
Uint8List frameOf(String text, {required double modulePx}) {
  final qr = QrImage(
    QrCode.fromData(data: text, errorCorrectLevel: QrErrorCorrectLevel.M),
  );
  const quiet = 4;
  final modules = qr.moduleCount + 2 * quiet;
  final half = modules * modulePx / 2;
  final cosA = cos(0.12), sinA = sin(0.12);

  final sharp = Uint8List(width * height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final dx = x - width / 2, dy = y - height / 2;
      final u = (cosA * dx + sinA * dy + half) / modulePx;
      final v = (-sinA * dx + cosA * dy + half) / modulePx;
      var lum = 120;
      if (u >= 0 && v >= 0 && u < modules && v < modules) {
        final col = u.floor() - quiet, row = v.floor() - quiet;
        final inside =
            col >= 0 && row >= 0 && col < qr.moduleCount && row < qr.moduleCount;
        lum = inside && qr.isDark(row, col) ? 55 : 195;
      }
      sharp[y * width + x] = lum;
    }
  }

  final noise = Random(1);
  final frame = Uint8List(stride * height);
  for (var y = 1; y < height - 1; y++) {
    for (var x = 1; x < width - 1; x++) {
      var sum = 0;
      for (var oy = -1; oy <= 1; oy++) {
        for (var ox = -1; ox <= 1; ox++) {
          sum += sharp[(y + oy) * width + x + ox];
        }
      }
      frame[y * stride + x] = (sum ~/ 9 + noise.nextInt(25) - 12).clamp(0, 255);
    }
  }
  return frame;
}

void main() {
  // The densest code the desktop shows: the first of a long queue.
  final densest = QueueCode.encode([
    for (var i = 0; i < 200; i++)
      'https://www.youtube.com/watch?v=vid${i.toString().padLeft(8, '0')}',
  ]).first;

  test('reads the densest queue code at four pixels a module', () {
    final frame = frameOf(densest, modulePx: 4);
    expect(readQr(frame, width, height, stride), densest);
  });

  test('reads it on another isolate too', () async {
    final frame = frameOf(densest, modulePx: 5);
    expect(await readQrInBackground(frame, width, height, stride), densest);
  });

  test('a frame with no code in it reads as nothing', () {
    final frame = Uint8List(stride * height)..fillRange(0, stride * height, 128);
    expect(readQr(frame, width, height, stride), isNull);
  });
}
