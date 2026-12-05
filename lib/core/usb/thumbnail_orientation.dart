import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'usb_media_provider.dart';

/// Returns clockwise quarter-turns only when the source pixels strongly match
/// a rotated preview. Both inputs are square, display-oriented RGBA images.
int thumbnailQuarterTurns(Uint8List source, Uint8List preview, int size) {
  if (size <= 0 ||
      source.length != size * size * 4 ||
      preview.length != source.length) {
    return 0;
  }
  final scores = List<int>.filled(4, 0);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final target = (y * size + x) * 4;
      for (var turn = 0; turn < 4; turn++) {
        final (sx, sy) = switch (turn) {
          1 => (y, size - 1 - x),
          2 => (size - 1 - x, size - 1 - y),
          3 => (size - 1 - y, x),
          _ => (x, y),
        };
        final offset = (sy * size + sx) * 4;
        for (var channel = 0; channel < 3; channel++) {
          scores[turn] += (source[target + channel] - preview[offset + channel])
              .abs();
        }
      }
    }
  }
  final ranked = [0, 1, 2, 3]..sort((a, b) => scores[a].compareTo(scores[b]));
  final best = ranked.first;
  // Refuse ambiguous matches and unrelated/cropped previews.
  if (best == 0 ||
      scores[best] >= size * size * 3 * 65 ||
      scores[best] * 10 >= scores[0] * 7 ||
      scores[best] * 10 >= scores[ranked[1]] * 8) {
    return 0;
  }
  return best;
}

Future<ui.Image> _decode(Uint8List bytes, {bool small = false}) async {
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: small ? 32 : null,
    targetHeight: small ? 32 : null,
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// iPhone WPD previews can omit the source's orientation even when the
/// embedded JPEG claims to be upright. Never infer a rotation from EXIF alone.
Future<Uint8List?> orientAppleHeicThumbnail(
  UsbMediaProvider provider,
  UsbDevice device,
  UsbMedia item,
  Uint8List preview,
) async {
  if (!device.isAppleMobile ||
      item.video ||
      !RegExp(r'\.hei[cf]$', caseSensitive: false).hasMatch(item.name) ||
      item.size == null ||
      item.size! <= 0 ||
      item.size! > 8 * 1024 * 1024) {
    return preview;
  }
  ui.Image? sourceImage, previewSmall, previewImage, output;
  try {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk
        in provider
            .original(device, item)
            .timeout(const Duration(seconds: 5))) {
      if (bytes.length + chunk.length > item.size!) return null;
      bytes.add(chunk);
    }
    if (bytes.length != item.size) return null;
    sourceImage = await _decode(bytes.takeBytes(), small: true);
    previewSmall = await _decode(preview, small: true);
    if (sourceImage.width != 32 ||
        sourceImage.height != 32 ||
        previewSmall.width != 32 ||
        previewSmall.height != 32) {
      return null;
    }
    final sourcePixels = await sourceImage.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    final previewPixels = await previewSmall.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (sourcePixels == null || previewPixels == null) return null;
    final turns = thumbnailQuarterTurns(
      sourcePixels.buffer.asUint8List(),
      previewPixels.buffer.asUint8List(),
      32,
    );
    if (turns == 0) return preview;
    previewImage = await _decode(preview);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final w = previewImage.width.toDouble(), h = previewImage.height.toDouble();
    switch (turns) {
      case 1:
        canvas.translate(h, 0);
        canvas.rotate(1.5707963267948966);
      case 2:
        canvas.translate(w, h);
        canvas.rotate(3.141592653589793);
      case 3:
        canvas.translate(0, w);
        canvas.rotate(-1.5707963267948966);
    }
    canvas.drawImage(previewImage, ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    try {
      output = await picture.toImage(
        turns.isOdd ? previewImage.height : previewImage.width,
        turns.isOdd ? previewImage.width : previewImage.height,
      );
    } finally {
      picture.dispose();
    }
    final encoded = await output.toByteData(format: ui.ImageByteFormat.png);
    return encoded?.buffer.asUint8List();
  } catch (_) {
    // A failed source read leaves the device preview intact and retryable.
    return null;
  } finally {
    sourceImage?.dispose();
    previewSmall?.dispose();
    previewImage?.dispose();
    output?.dispose();
  }
}
