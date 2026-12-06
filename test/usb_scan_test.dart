import 'dart:async';

import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> item(int id) => {
  'id': '$id',
  'name': 'IMG_$id.HEIC',
  'size': null,
  'video': id.isOdd,
  'folders': [
    {'id': 'storage${id % 2}', 'name': 'Storage ${id % 2}'},
    for (var level = 0; level < 40; level++)
      {'id': 'level$level', 'name': 'Folder $level'},
  ],
};
Map<String, dynamic> summary(int count, {bool complete = true}) => {
  'event': complete ? 'scanCompleted' : 'scanIncomplete',
  'foldersVisited': 83,
  'errors': complete ? 0 : 1,
  'photos': (count + 1) ~/ 2,
  'videos': count ~/ 2,
};

void main() {
  test('a stalled response times out, cancels upstream and never completes successfully', () async {
    var cancelled = false;
    final records = StreamController<Map<String, dynamic>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final updates = <UsbScanProgress>[];
    await expectLater(
      decodeUsbMediaScan(
        records.stream.timeout(const Duration(milliseconds: 5)),
        onProgress: updates.add,
      ).toList(),
      throwsA(isA<TimeoutException>()),
    );
    expect(cancelled, isTrue);
    expect(updates.last.state, UsbScanState.failed);
    expect(updates.any((e) => e.state == UsbScanState.complete), isFalse);
    await records.close();
  });
  test(
    'repeat unchanged deep multi-storage catalog with 6000 objects',
    () async {
      List<String>? previous;
      for (var scan = 0; scan < 3; scan++) {
        final updates = <UsbScanProgress>[];
        final catalog = MediaCatalog();
        final media = await decodeUsbMediaScan(
          Stream.fromIterable([
            for (var id = 0; id < 6000; id++) item(id),
            item(0),
            item(5999),
            summary(6000),
          ]),
          onProgress: updates.add,
        ).toList();
        catalog.addAll(media);
        final ids = media.map((e) => e.id).toList();
        if (previous != null) expect(ids, previous);
        previous = ids;
        expect(catalog.count(MediaCategory.all), 6000);
        expect(catalog.count(MediaCategory.photos), 3000);
        expect(catalog.count(MediaCategory.videos), 3000);
        expect(catalog.view(MediaCategory.folders).folders.length, 2);
        expect(updates.first.state, UsbScanState.scanning);
        expect(updates.last.state, UsbScanState.complete);
        expect(updates.last.foldersVisited, 83);
      }
    },
  );

  test(
    'protected service folders are counted but do not fail the scan',
    () async {
      final updates = <UsbScanProgress>[];
      final media = await decodeUsbMediaScan(
        Stream.fromIterable([
          item(0),
          {
            'event': 'scanSkipped',
            'id': 'a',
            'code': 2147753993,
            'stage': 'open',
          },
          {
            'event': 'scanSkipped',
            'id': 'b',
            'code': 2147753993,
            'stage': 'open',
          },
          item(1),
          {...summary(2), 'skippedServiceFolders': 2},
        ]),
        onProgress: updates.add,
      ).toList();
      expect(media.length, 2);
      expect(updates.last.state, UsbScanState.complete);
      expect(updates.last.errors, 0);
      expect(updates.last.skippedServiceFolders, 2);
    },
  );
  test(
    'a skipped-folder count that does not match the events is rejected',
    () async {
      await expectLater(
        decodeUsbMediaScan(
          Stream.fromIterable([
            item(0),
            {
              'event': 'scanSkipped',
              'id': 'a',
              'code': 2147753993,
              'stage': 'open',
            },
            item(1),
            {...summary(2), 'skippedServiceFolders': 5},
          ]),
        ).toList(),
        throwsFormatException,
      );
    },
  );
  test(
    'permanent folder error preserves siblings and exposes detail',
    () async {
      final media = <UsbMedia>[], updates = <UsbScanProgress>[];
      await expectLater(
        decodeUsbMediaScan(
          Stream.fromIterable([
            item(0),
            {
              'event': 'scanError',
              'id': 'folder',
              'operation': 'enumeration',
              'code': 5,
            },
            item(1),
            summary(2, complete: false),
          ]),
          onProgress: updates.add,
        ).forEach(media.add),
        throwsA(isA<UsbMediaScanIncomplete>()),
      );
      expect(media.length, 2);
      expect(updates.last.state, UsbScanState.incomplete);
      expect(updates.last.errors, 1);
      expect(updates.last.lastError, contains('folder'));
    },
  );

  test(
    'missing terminal record and inconsistent counts never report success',
    () async {
      for (final records in [
        [item(0)],
        [item(0), summary(2)],
      ]) {
        final updates = <UsbScanProgress>[];
        await expectLater(
          decodeUsbMediaScan(
            Stream.fromIterable(records),
            onProgress: updates.add,
          ).toList(),
          throwsA(isA<UsbMediaScanIncomplete>()),
        );
        expect(updates.last.state, UsbScanState.incomplete);
      }
    },
  );

  test(
    'a helper error after its summary overrides claimed completion',
    () async {
      final updates = <UsbScanProgress>[];
      Stream<Map<String, dynamic>> records() async* {
        yield item(0);
        yield summary(1);
        throw StateError('helper failed');
      }

      await expectLater(
        decodeUsbMediaScan(records(), onProgress: updates.add).toList(),
        throwsStateError,
      );
      expect(updates.any((e) => e.state == UsbScanState.complete), isFalse);
      expect(updates.last.state, UsbScanState.incomplete);
    },
  );

  test(
    'optional metadata decoding never drops an identifiable photo',
    () async {
      final media = <UsbMedia>[];
      await expectLater(
        decodeUsbMediaScan(
          Stream.fromIterable([
            {
              ...item(0),
              'size': 'bad',
              'created': 'bad',
              'durationMs': 'bad',
              'folders': [false],
            },
            item(1),
            summary(2),
          ]),
        ).forEach(media.add),
        throwsA(isA<UsbMediaScanIncomplete>()),
      );
      expect(media.length, 2);
      expect(media.first.size, isNull);
      expect(media.first.created, isNull);
      expect(media.first.folders, isEmpty);
    },
  );

  test(
    'disconnect before and during enumeration reports failed or incomplete',
    () async {
      for (final partial in [false, true]) {
        final updates = <UsbScanProgress>[];
        Stream<Map<String, dynamic>> records() async* {
          if (partial) yield item(0);
          throw StateError('disconnected');
        }

        await expectLater(
          decodeUsbMediaScan(records(), onProgress: updates.add).toList(),
          throwsStateError,
        );
        expect(
          updates.last.state,
          partial ? UsbScanState.incomplete : UsbScanState.failed,
        );
      }
    },
  );

  test(
    'cancellation propagates upstream without a false completed state',
    () async {
      var cancelled = false;
      final records = StreamController<Map<String, dynamic>>(
        onCancel: () {
          cancelled = true;
        },
      );
      final updates = <UsbScanProgress>[];
      final sub = decodeUsbMediaScan(
        records.stream,
        onProgress: updates.add,
      ).listen((_) {});
      records.add(item(0));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(cancelled, isTrue);
      expect(updates.any((e) => e.state == UsbScanState.complete), isFalse);
      await records.close();
    },
  );
}
