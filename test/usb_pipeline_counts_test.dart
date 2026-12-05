import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, int> counts() => {
  'objectReferences': 12,
  'objectsEnumerated': 10,
  'invalidReferences': 0,
  'containers': 3,
  'excludedNonMedia': 5,
  'unclassified': 0,
  'metadataUnavailable': 0,
  'unprocessed': 0,
  'hiddenMedia': 1,
};
Map<String, dynamic> terminal(Map<String, int> diagnostics) => {
  'event': 'scanCompleted',
  'foldersVisited': 4,
  'photos': 1,
  'videos': 1,
  'errors': 0,
  'diagnostics': diagnostics,
};
const photo = UsbMedia(id: 'a', name: 'IMG_1.HEIC', size: null, video: false);
const video = UsbMedia(id: 'b', name: 'IMG_2.MOV', size: null, video: true);
Stream<Map<String, dynamic>> records(Map<String, int> diagnostics) =>
    Stream.fromIterable([
      {'id': photo.id, 'name': photo.name, 'video': photo.video},
      {'id': video.id, 'name': video.name, 'video': video.video},
      terminal(diagnostics),
    ]);

void main() {
  test(
    'accounts for every enumerated object without treating exclusions as media',
    () async {
      final updates = <UsbScanProgress>[];
      final entries = await decodeUsbMediaScan(
        records(counts()),
        onProgress: updates.add,
      ).toList();
      final catalog = MediaCatalog()..addAll(entries);
      final result = updates.last;
      expect(result.state, UsbScanState.complete);
      expect(result.enumeration!.objectsEnumerated, 10);
      expect(result.enumeration!.duplicateReferences, 2);
      expect(result.enumeration!.hiddenMedia, 1);
      expect(result.enumeration!.accountsFor(entries.length), isTrue);
      expect(result.mediaAccepted, 2);
      expect(result.photosAccepted, 1);
      expect(result.videosAccepted, 1);
      expect(
        catalog.matchesScan(objectIds: {'a', 'b'}, photos: 1, videos: 1),
        isTrue,
      );
      expect(catalog.view(MediaCategory.videos).items.length, 1);
      expect(catalog.count(MediaCategory.all), 2);
    },
  );
  for (final mismatch in [
    {'objectsEnumerated': 11},
    {'objectReferences': 9},
    {'hiddenMedia': 3},
    {'unprocessed': 1},
    {'unclassified': 1},
    {'metadataUnavailable': 1},
    {'excludedSidecars': 6},
  ]) {
    test(
      'inconsistent native counts $mismatch cannot report completion',
      () async {
        final entries = <UsbMedia>[], updates = <UsbScanProgress>[];
        await expectLater(
          decodeUsbMediaScan(
            records({...counts(), ...mismatch}),
            onProgress: updates.add,
          ).forEach(entries.add),
          throwsA(isA<UsbMediaScanIncomplete>()),
        );
        expect(entries.length, 2);
        expect(updates.last.state, UsbScanState.incomplete);
      },
    );
  }
  test(
    'invalid diagnostic numbers are protocol failures, not zero counts',
    () async {
      await expectLater(
        decodeUsbMediaScan(records({...counts(), 'containers': -1})).toList(),
        throwsFormatException,
      );
    },
  );
  test(
    'catalog reconciliation checks identities, kinds and count despite filters',
    () {
      final catalog = MediaCatalog()..addAll([photo, video, photo]);
      catalog.view(MediaCategory.photos, origins: {MediaOrigin.screen});
      expect(
        catalog.matchesScan(objectIds: {'a', 'b'}, photos: 1, videos: 1),
        isTrue,
      );
      expect(
        catalog.matchesScan(objectIds: {'a', 'c'}, photos: 1, videos: 1),
        isFalse,
      );
      expect(
        catalog.matchesScan(objectIds: {'a'}, photos: 1, videos: 0),
        isFalse,
      );
      expect(
        catalog.matchesScan(objectIds: {'a', 'b'}, photos: 2, videos: 0),
        isFalse,
      );
    },
  );
  test('diagnostic export contains counts only', () {
    final data = UsbEnumerationCounts.fromJson(counts()).toJson();
    expect(data.values, everyElement(isA<int>()));
    expect(
      data.keys.any((k) => k.contains('name') || k.contains('deviceId')),
      isFalse,
    );
  });
}
