import 'dart:typed_data';

import 'package:elio/core/usb/thumbnail_orientation.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

class _Provider implements UsbMediaProvider {
  int reads = 0;
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) {
    reads++;
    return Stream.error(StateError('unavailable'));
  }

  @override
  Future<List<UsbDevice>> devices() async => [];
  @override
  Stream<UsbMedia> media(UsbDevice device) => const Stream.empty();
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;
}

void main() {
  test('chooses a clear match and leaves upright, symmetric and invalid data alone', () {
    const n = 4;
    final source = Uint8List(n * n * 4);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final i = (y * n + x) * 4;
        source[i] = x * 61;
        source[i + 1] = y * 59;
        source[i + 2] = (x * 41 + y * 23) % 256;
        source[i + 3] = 255;
      }
    }
    final sideways = Uint8List(source.length);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final from = (x * n + (n - 1 - y)) * 4;
        final to = (y * n + x) * 4;
        sideways.setRange(to, to + 4, source, from);
      }
    }
    expect(thumbnailQuarterTurns(source, source, n), 0);
    expect(thumbnailQuarterTurns(source, sideways, n), 1);
    final uniform = Uint8List.fromList(List.filled(n * n * 4, 128));
    expect(thumbnailQuarterTurns(uniform, uniform, n), 0);
    expect(thumbnailQuarterTurns(source, Uint8List(2), n), 0);
  });

  test('Android and non-HEIC photos do not trigger source reads', () async {
    final provider = _Provider();
    final bytes = Uint8List.fromList([1, 2, 3]);
    const android = UsbDevice(id: 'android', name: 'Android', manufacturer: '');
    const iphone = UsbDevice(
      id: 'iphone',
      name: 'iPhone',
      manufacturer: 'Apple',
    );
    const heic = UsbMedia(id: '1', name: 'x.heic', size: 3, video: false);
    const jpeg = UsbMedia(id: '2', name: 'x.jpg', size: 3, video: false);
    expect(
      await orientAppleHeicThumbnail(provider, android, heic, bytes),
      same(bytes),
    );
    expect(
      await orientAppleHeicThumbnail(provider, iphone, jpeg, bytes),
      same(bytes),
    );
    expect(provider.reads, 0);
    expect(
      await orientAppleHeicThumbnail(provider, iphone, heic, bytes),
      isNull,
    );
    expect(provider.reads, 1);
  });
}
