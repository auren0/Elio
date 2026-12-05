import 'dart:io';

import 'package:elio/core/usb/disk_thumbnail_cache.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'real device thumbnail can be reused from persistent storage',
    skip: !const bool.fromEnvironment('ELIO_THUMB_LIVE_TEST'),
    () async {
      final provider = WindowsUsbMediaProvider(
        executable: File('build/windows/x64/runner/Debug/elio_wpd.exe')
            .absolute
            .path,
      );
      final devices = await provider.devices();
      expect(devices, isNotEmpty);
      final device = devices.first;
      final items = await provider.media(device).take(40).toList();
      final folder = await Directory.systemTemp.createTemp('elio_live_thumb_');
      try {
        for (final item in items) {
          final key = DiskThumbnailCache.key(device, item);
          if (key == null) continue;
          final usbWatch = Stopwatch()..start();
          final bytes = await provider.thumbnail(device, item);
          usbWatch.stop();
          if (bytes == null || bytes.isEmpty) continue;
          await DiskThumbnailCache(directory: () async => folder)
              .write(key, bytes);
          final diskWatch = Stopwatch()..start();
          final cached = await DiskThumbnailCache(directory: () async => folder)
              .read(key);
          diskWatch.stop();
          expect(cached, bytes);
          debugPrint(
            'Real-device thumbnail: USB ${usbWatch.elapsedMilliseconds} ms; fresh cache instance ${diskWatch.elapsedMilliseconds} ms',
          );
          return;
        }
        fail('No cacheable thumbnail exposed in the sample');
      } finally {
        await folder.delete(recursive: true);
      }
    },
  );
}
