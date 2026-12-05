import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:elio/core/usb/disk_thumbnail_cache.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('elio_thumb_'));
  tearDown(() async => dir.delete(recursive: true));
  const device = UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Test');
  final media = UsbMedia(
    id: 'photo',
    name: 'a.jpg',
    size: 42,
    video: false,
    modified: DateTime(2024),
  );
  test('video cache version changes without invalidating photo keys', () {
    String oldKey(UsbMedia item) => sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'v1',
              device.id,
              item.id,
              item.name,
              item.size,
              item.modified!.toIso8601String(),
              null,
              null,
              item.video,
              <Object>[],
            ]),
          ),
        )
        .toString();
    final video = UsbMedia(
      id: 'video',
      name: 'a.mp4',
      size: 42,
      video: true,
      modified: DateTime(2024),
    );
    expect(DiskThumbnailCache.key(device, media), oldKey(media));
    expect(DiskThumbnailCache.key(device, video), isNot(oldKey(video)));
  });
  test('only iPhone HEIC photo cache keys are revised for orientation', () {
    const apple = UsbDevice(
      id: 'iphone',
      name: 'iPhone',
      manufacturer: 'Apple',
    );
    const android = UsbDevice(id: 'android', name: 'Android', manufacturer: '');
    final heic = UsbMedia(
      id: 'a',
      name: 'a.HEIC',
      size: 42,
      video: false,
      modified: DateTime(2024),
    );
    final jpeg = UsbMedia(
      id: 'a',
      name: 'a.jpg',
      size: 42,
      video: false,
      modified: DateTime(2024),
    );
    String legacy(UsbDevice device, UsbMedia item) => sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'v1',
              device.id,
              item.id,
              item.name,
              item.size,
              item.modified!.toIso8601String(),
              null,
              null,
              false,
              <Object>[],
            ]),
          ),
        )
        .toString();
    expect(DiskThumbnailCache.key(apple, heic), isNot(legacy(apple, heic)));
    expect(DiskThumbnailCache.key(android, heic), legacy(android, heic));
    expect(DiskThumbnailCache.key(apple, jpeg), legacy(apple, jpeg));
  });
  test('keys distinguish devices and source versions; unversioned files are not persisted', () {
    final first = DiskThumbnailCache.key(device, media);
    expect(first, isNotNull);
    expect(
      DiskThumbnailCache.key(
        const UsbDevice(id: 'other', name: 'Phone', manufacturer: 'Test'),
        media,
      ),
      isNot(first),
    );
    expect(
      DiskThumbnailCache.key(
        device,
        UsbMedia(
          id: 'photo',
          name: 'a.jpg',
          size: 43,
          video: false,
          modified: DateTime(2024),
        ),
      ),
      isNot(first),
    );
    expect(
      DiskThumbnailCache.key(
        device,
        const UsbMedia(id: 'photo', name: 'a.jpg', size: 42, video: false),
      ),
      isNull,
    );
  });
  test('persists across instances and detects corruption', () async {
    final key = DiskThumbnailCache.key(device, media)!;
    final first = DiskThumbnailCache(directory: () async => dir);
    await first.write(key, Uint8List.fromList([1, 2, 3]));
    final restarted = DiskThumbnailCache(directory: () async => dir);
    expect(await restarted.read(key), [1, 2, 3]);
    final file = File('${dir.path}${Platform.pathSeparator}$key.thumb');
    await file.writeAsBytes(List.filled(35, 9));
    expect(await restarted.read(key), isNull);
    expect(await file.exists(), isFalse);
  });
  test('removing an invalid entry permits a fresh cache round trip', () async {
    final key = DiskThumbnailCache.key(device, media)!;
    final cache = DiskThumbnailCache(directory: () async => dir);
    await cache.write(key, Uint8List.fromList([1, 2, 3]));
    await cache.remove(key);
    expect(await cache.read(key), isNull);
    await cache.write(key, Uint8List.fromList([4, 5, 6]));
    expect(await cache.read(key), [4, 5, 6]);
  });
  test(
    'evicts least recently used files and enforces the byte budget',
    () async {
      final cache = DiskThumbnailCache(
        directory: () async => dir,
        maxBytes: 70,
      );
      final keys = List.generate(
        3,
        (i) => DiskThumbnailCache.key(
          device,
          UsbMedia(
            id: '$i',
            name: '$i.jpg',
            size: 1,
            video: false,
            modified: DateTime(2024),
          ),
        )!,
      );
      await cache.write(keys[0], Uint8List.fromList([1, 2, 3]));
      await cache.write(keys[1], Uint8List.fromList([4, 5, 6]));
      await cache.read(keys[0]);
      await cache.write(keys[2], Uint8List.fromList([7, 8, 9]));
      expect(await cache.read(keys[1]), isNull);
      expect(await cache.read(keys[0]), [1, 2, 3]);
      expect(await cache.read(keys[2]), [7, 8, 9]);
      final size = await dir
          .list()
          .where((e) => e is File)
          .cast<File>()
          .fold<int>(0, (n, f) => n + f.lengthSync());
      expect(size, lessThanOrEqualTo(70));
    },
  );
}
