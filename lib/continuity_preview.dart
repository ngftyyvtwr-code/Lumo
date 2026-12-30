import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// An optional, bounded thumbnail for display in a read-only chat copy.
/// Local paths, camera metadata and screen captures do not travel with it.
class ContinuityPreview {
  static const maxLength = 160000;
  static const maxSide = 320;

  static Future<String> fromFile(String path) async {
    final file = File(path);
    if (await file.length() > 24 * 1024 * 1024) {
      throw const FormatException('图片太大，请改为只发送文字。');
    }
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    ui.ImageDescriptor? descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width * descriptor.height > 64000000) {
        throw const FormatException('图片尺寸过大。');
      }
      for (final size in [maxSide, 180]) {
        final ratio = min(1.0, size / max(descriptor.height, descriptor.width));
        final codec = await descriptor.instantiateCodec(
          targetWidth: max(1, (descriptor.width * ratio).round()),
          targetHeight: max(1, (descriptor.height * ratio).round()),
        );
        ui.Image? image;
        try {
          image = (await codec.getNextFrame()).image;
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          if (bytes != null && bytes.lengthInBytes <= maxLength * 3 ~/ 4) {
            return base64Encode(bytes.buffer
                .asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
          }
        } finally {
          image?.dispose();
          codec.dispose();
        }
      }
      throw const FormatException('图片预览过大。');
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  static bool valid(Object? encoded) {
    if (encoded is! String || encoded.isEmpty || encoded.length > maxLength)
      return false;
    try {
      final data = ByteData.sublistView(base64Decode(encoded));
      if (data.lengthInBytes < 33 ||
          data.getUint32(0) != 0x89504e47 ||
          data.getUint32(4) != 0x0d0a1a0a ||
          data.getUint32(8) != 13 ||
          data.getUint32(12) != 0x49484452) return false;
      final width = data.getUint32(16);
      final height = data.getUint32(20);
      return width > 0 && height > 0 && width <= maxSide && height <= maxSide;
    } on FormatException {
      return false;
    }
  }
}
