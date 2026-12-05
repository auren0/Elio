import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'generic iPhone PNG/HEIC names, size and dates cannot identify screenshots',
    () {
      final images = [
        for (final ext in ['PNG', 'HEIC', 'JPG'])
          UsbMedia(
            id: ext,
            name: 'IMG_1234.$ext',
            size: 2048,
            video: false,
            created: DateTime(2026, 11, 12),
            modified: DateTime(2026, 11, 12),
            folders: const [
              UsbFolder(id: 'storage', name: 'Internal Storage'),
              UsbFolder(id: 'date', name: '202611_a'),
            ],
          ),
      ];
      final catalog = MediaCatalog()..isAppleMobile = true;
      catalog.addAll(images);
      expect(catalog.count(MediaCategory.screenshots), 0);
      expect(catalog.view(MediaCategory.screenshots).items, isEmpty);
      expect(catalog.count(MediaCategory.photos), 3);
      expect(catalog.view(MediaCategory.all).items.length, 3);
      for (final image in images) {
        expect(MediaCatalog.isScreenshot(image), isFalse);
        expect(
          MediaCatalog.origin(image, isAppleMobile: true),
          MediaOrigin.unknown,
        );
      }
    },
  );

  test('explicit screenshot folder or filename keeps counts and filters consistent', () {
    const images = [
      UsbMedia(
        id: 'a',
        name: 'IMG_0001.PNG',
        size: null,
        video: false,
        folders: [UsbFolder(id: 'shots', name: 'Screenshots')],
      ),
      UsbMedia(
        id: 'b',
        name: 'Screenshot_2026-11-12.HEIC',
        size: null,
        video: false,
      ),
      UsbMedia(id: 'c', name: 'IMG_0003.PNG', size: null, video: false),
      UsbMedia(
        id: 'v',
        name: 'IMG_0004.MOV',
        size: null,
        video: true,
        folders: [UsbFolder(id: 'shots', name: 'Screenshots')],
      ),
    ];
    for (final apple in [true, false]) {
      final catalog = MediaCatalog()..isAppleMobile = apple;
      catalog.addAll([...images, images.first]);
      expect(catalog.count(MediaCategory.screenshots), 2);
      expect(
        catalog.view(MediaCategory.screenshots).items.map((e) => e.id).toSet(),
        {'a', 'b'},
      );
      expect(
        catalog
            .view(MediaCategory.screenshots, origins: {MediaOrigin.screen})
            .items
            .length,
        2,
      );
      expect(catalog.count(MediaCategory.photos), 3);
    }
  });

  test('iPhone limitation is localized in Russian', () {
    const text =
        'Some iPhone screenshots cannot be identified over USB. Recognition uses explicit names, folders and supported embedded capture metadata. Other images remain in Photos and All.';
    expect(const AppLocalizations(Locale('ru')).text(text), isNot(text));
  });
}
