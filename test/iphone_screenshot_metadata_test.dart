import 'dart:typed_data';
import 'dart:async';

import 'package:exif/exif.dart';
import 'package:elio/core/usb/iphone_screenshot_metadata.dart';
import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

IfdTag tag(String text) =>
    IfdTag(tag: 0, tagType: 'ASCII', printable: text, values: const IfdNone());
Map<String, IfdTag> marked() => {
  'EXIF UserComment': tag('Screenshot'),
  'Image ImageDescription': tag('Screenshot'),
};

String fixtureTiff() {
  final data = Uint8List(85), bytes = ByteData(85);
  data[0] = 73;
  data[1] = 73;
  void u16(int offset, int value) =>
      bytes.setUint16(offset, value, Endian.little);
  void u32(int offset, int value) =>
      bytes.setUint32(offset, value, Endian.little);
  u16(2, 42);
  u32(4, 8);
  u16(8, 2);
  u16(10, 0x010e);
  u16(12, 2);
  u32(14, 11);
  u32(18, 56);
  u16(22, 0x8769);
  u16(24, 4);
  u32(26, 1);
  u32(30, 38);
  u16(38, 1);
  u16(40, 0x9286);
  u16(42, 7);
  u32(44, 18);
  u32(48, 67);
  final buffer = bytes.buffer.asUint8List();
  buffer[0] = data[0];
  buffer[1] = data[1];
  buffer.setRange(56, 67, 'Screenshot\u0000'.codeUnits);
  buffer.setRange(67, 85, 'ASCII\u0000\u0000\u0000Screenshot'.codeUnits);
  return buffer.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
}

void main() {
  test('cyclic IFDs, excessive counts and vendor blocks cannot hang the metadata decoder', () async {
    final hex = fixtureTiff();
    Uint8List bytes() => Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
    expect(isBoundedCaptureTiff(bytes()), isTrue);
    for (final corruption in ['cycle', 'count', 'vendor']) {
      final bad = bytes(), view = ByteData.sublistView(bad);
      if (corruption == 'cycle') view.setUint32(34, 8, Endian.little);
      if (corruption == 'count') view.setUint32(14, 0xffffffff, Endian.little);
      if (corruption == 'vendor') view.setUint16(10, 0x927c, Endian.little);
      expect(isBoundedCaptureTiff(bad), isFalse);
      final result = await enrichAppleScreenshotMetadata({
        'video': false,
        'pngMetadataChecked': true,
        'pngExifHex': bad
            .map((v) => v.toRadixString(16).padLeft(2, '0'))
            .join(),
      });
      expect(result['captureMetadataScreenshot'], isFalse);
    }
  });
  final png = <String, dynamic>{
    'id': 'p',
    'persistentId': 'puid',
    'name': 'IMG_1.PNG',
    'size': 85,
    'video': false,
  };
  final end = <String, dynamic>{
    'event': 'scanCompleted',
    'foldersVisited': 1,
    'photos': 1,
    'videos': 0,
    'errors': 0,
  };
  test('metadata is requested after enumeration closes and produces one catalog identity', () async {
    var enumerationClosed = false;
    Stream<Map<String, dynamic>> native() async* {
      yield png;
      yield end;
      enumerationClosed = true;
    }

    final rows = enrichAppleScreenshotRecords(native(), (_) {
      expect(enumerationClosed, isTrue);
      return Stream.value({
        'pngMetadataChecked': true,
        'pngExifHex': fixtureTiff(),
      });
    });
    final entries = await decodeUsbMediaScan(rows).toList();
    expect(entries.length, 1);
    expect(entries.single.captureMetadataScreenshot, isTrue);
  });
  test('probes run in parallel but results keep scan order', () async {
    final rows = [
      for (var i = 0; i < 10; i++)
        {...png, 'id': 'p$i', 'persistentId': 'u$i', 'name': 'IMG_$i.PNG'},
    ];
    var running = 0, peak = 0;
    final entries = await decodeUsbMediaScan(
      enrichAppleScreenshotRecords(
        Stream.fromIterable([
          ...rows,
          {...end, 'photos': 10},
        ]),
        (row) {
          // Earlier items finish later, so order only holds if it is enforced.
          final index = int.parse((row['id'] as String).substring(1));
          return Stream.fromFuture(() async {
            running++;
            if (running > peak) peak = running;
            await Future<void>.delayed(
              Duration(milliseconds: (10 - index) * 5),
            );
            running--;
            return <String, dynamic>{
              'pngMetadataChecked': true,
              'pngExifHex': '',
            };
          }());
        },
      ),
    ).toList();
    expect(entries.map((e) => e.id), [for (var i = 0; i < 10; i++) 'p$i']);
    expect(peak, applePngProbeParallelism);
  });
  test(
    'metadata errors retain the normal photo and enumeration completion',
    () async {
      final entries = await decodeUsbMediaScan(
        enrichAppleScreenshotRecords(
          Stream.fromIterable([png, end]),
          (_) => Stream.error(StateError('metadata unavailable')),
        ),
      ).toList();
      expect(entries.length, 1);
      expect(entries.single.captureMetadataScreenshot, isFalse);
    },
  );
  test(
    'native failure flushes deferred PNGs without any metadata request',
    () async {
      Stream<Map<String, dynamic>> native() async* {
        yield png;
        throw StateError('disconnected');
      }

      final entries = <UsbMedia>[];
      await expectLater(
        decodeUsbMediaScan(
          enrichAppleScreenshotRecords(native(), (_) {
            fail('metadata must not be requested after disconnect');
          }),
        ).forEach(entries.add),
        throwsStateError,
      );
      expect(entries.length, 1);
    },
  );
  test('bounded byte budget and missing persistent identity skip optional reads only', () async {
    final rows = [
      png,
      {...png, 'id': 'unknown', 'persistentId': null},
      {...end, 'photos': 2},
    ];
    final entries = await decodeUsbMediaScan(
      enrichAppleScreenshotRecords(Stream.fromIterable(rows), (_) {
        fail('budget and missing identity must prevent resource reads');
      }, maxMetadataBytes: 1),
    ).toList();
    expect(entries.length, 2);
    expect(entries.any((e) => e.captureMetadataScreenshot), isFalse);
  });
  test('cancellation interrupts a stalled metadata helper', () async {
    final started = Completer<void>();
    var cancelled = false;
    final probe = StreamController<Map<String, dynamic>>(
      onListen: started.complete,
      onCancel: () async {
        cancelled = true;
      },
    );
    final sub = decodeUsbMediaScan(
      enrichAppleScreenshotRecords(
        Stream.fromIterable([png, end]),
        (_) => probe.stream,
      ),
    ).listen((_) {});
    await started.future;
    await sub.cancel();
    expect(cancelled, isTrue);
    await probe.close();
  });
  test(
    'stop optional resource requests after two consecutive transport errors',
    () async {
      var calls = 0;
      final rows = [
        for (var i = 0; i < 12; i++)
          {...png, 'id': 'p$i', 'persistentId': 'puid$i'},
        {...end, 'photos': 12},
      ];
      final entries = await decodeUsbMediaScan(
        enrichAppleScreenshotRecords(Stream.fromIterable(rows), (_) {
          calls++;
          return Stream.error(StateError('transport unavailable'));
        }),
      ).toList();
      // Probes already running when the failures show up cannot be recalled;
      // everything queued behind them is skipped.
      expect(calls, applePngProbeParallelism);
      expect(entries.length, 12);
    },
  );
  test(
    'requires both explicit capture markers with no conflicting camera tags',
    () {
      expect(hasApplePngScreenshotTags(marked()), isTrue);
      expect(
        hasApplePngScreenshotTags({'EXIF UserComment': tag('Screenshot')}),
        isFalse,
      );
      expect(
        hasApplePngScreenshotTags({
          'Image ImageDescription': tag('Screenshot'),
        }),
        isFalse,
      );
      expect(hasApplePngScreenshotTags({}), isFalse);
      for (final key in [
        'Image Model',
        'EXIF LensModel',
        'EXIF ExposureTime',
        'EXIF FNumber',
        'EXIF FocalLength',
        'EXIF ISOSpeedRatings',
      ]) {
        expect(
          hasApplePngScreenshotTags({...marked(), key: tag('camera data')}),
          isFalse,
        );
      }
      expect(
        hasApplePngScreenshotTags({
          ...marked(),
          'EXIF UserComment': tag('A screenshot of a holiday'),
        }),
        isFalse,
      );
    },
  );
  test('screen dimensions, PNG format and iOS software never substitute for capture markers', () {
    final ambiguous = {
      'EXIF ExifImageWidth': tag('828'),
      'EXIF ExifImageLength': tag('1792'),
      'Image Software': tag('iOS 26'),
    };
    expect(hasApplePngScreenshotTags(ambiguous), isFalse);
    expect(
      hasApplePngScreenshotTags({
        ...ambiguous,
        'EXIF UserComment': tag('Screenshot'),
      }),
      isFalse,
    );
  });
  test('decode bounded TIFF from real PNG path and preserve gallery counts/origins', () async {
    final row = await enrichAppleScreenshotMetadata({
      'id': 'one',
      'name': 'IMG_0001.PNG',
      'video': false,
      'pngMetadataChecked': true,
      'pngExifHex': fixtureTiff(),
    });
    expect(row['captureMetadataScreenshot'], isTrue);
    expect(row.containsKey('pngExifHex'), isFalse);
    final media = await decodeUsbMediaScan(
      Stream.fromIterable([
        row,
        {
          'event': 'scanCompleted',
          'foldersVisited': 1,
          'photos': 1,
          'videos': 0,
          'errors': 0,
        },
      ]),
    ).toList();
    final catalog = MediaCatalog()..isAppleMobile = true;
    catalog.addAll(media);
    expect(catalog.count(MediaCategory.all), 1);
    expect(catalog.count(MediaCategory.photos), 1);
    expect(catalog.count(MediaCategory.screenshots), 1);
    expect(
      catalog
          .view(MediaCategory.screenshots, origins: {MediaOrigin.screen})
          .items
          .single
          .id,
      'one',
    );
  });
  test(
    'missing, oversized and malformed metadata retain ordinary PNG/HEIC photos',
    () async {
      for (final hex in [
        null,
        'zz',
        '0' * (128 * 1024 + 2),
        '0011',
        fixtureTiff(),
      ]) {
        final result = await enrichAppleScreenshotMetadata({
          'name': 'IMG_0002.HEIC',
          'video': false,
          'pngMetadataChecked': hex != fixtureTiff(),
          'pngExifHex': hex,
        });
        expect(result['captureMetadataScreenshot'], isFalse);
      }
    },
  );
  test('video objects cannot be classified from image metadata', () async {
    final row = await enrichAppleScreenshotMetadata({
      'video': true,
      'pngMetadataChecked': true,
      'pngExifHex': fixtureTiff(),
    });
    expect(row['captureMetadataScreenshot'], isFalse);
  });
}
