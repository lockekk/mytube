import 'dart:isolate';
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// The text of the QR code in a camera frame's brightness plane, or null
/// if there is none it can read.
String? readQr(Uint8List luma, int width, int height, int bytesPerRow) {
  final source = _LumaSource(luma, width, height, bytesPerRow);
  try {
    return QRCodeReader()
        .decode(
          BinaryBitmap(HybridBinarizer(source)),
          hints: DecodeHints()..put(DecodeHintType.tryHarder),
        )
        .text;
  } on ReaderException {
    return null;
  }
}

/// [readQr] on another isolate, so the camera preview keeps moving.
Future<String?> readQrInBackground(
  Uint8List luma,
  int width,
  int height,
  int bytesPerRow,
) =>
    Isolate.run(() => readQr(luma, width, height, bytesPerRow));

class _LumaSource extends LuminanceSource {
  _LumaSource(Uint8List luma, super.width, super.height, this._stride)
      : _luma = Int8List.view(luma.buffer, luma.offsetInBytes, luma.length);

  final Int8List _luma;
  final int _stride;

  @override
  Int8List getRow(int y, Int8List? row) {
    if (row == null || row.length < width) row = Int8List(width);
    row.setRange(0, width, _luma, y * _stride);
    return row;
  }

  @override
  Int8List getMatrix() {
    final matrix = Int8List(width * height);
    for (var y = 0; y < height; y++) {
      matrix.setRange(y * width, (y + 1) * width, _luma, y * _stride);
    }
    return matrix;
  }
}
