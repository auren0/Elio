import 'package:elio/core/settings/appearance_settings.dart';
import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

UsbMedia item(
  String id,
  List<String> folders, {
  bool video = false,
  String name = 'same.jpg',
}) => UsbMedia(
  id: id,
  name: name,
  size: 1,
  video: video,
  folders: [
    for (var i = 0; i < folders.length; i++)
      UsbFolder(id: '$i-${folders[i]}', name: folders[i]),
  ],
);

void main() {
  test('classifies only clear non-conflicting folder evidence', () {
    expect(
      MediaCatalog.origin(item('1', ['DCIM', 'Camera'])),
      MediaOrigin.camera,
    );
    expect(
      MediaCatalog.origin(item('2', ['DCIM', '100APPLE'])),
      MediaOrigin.unknown,
    );
    expect(
      MediaCatalog.origin(item('3', ['Download'])),
      MediaOrigin.downloaded,
    );
    expect(
      MediaCatalog.origin(
        item('4', ['Movies', 'Screen recordings'], video: true),
      ),
      MediaOrigin.screen,
    );
    expect(
      MediaCatalog.origin(item('5', ['Downloads', 'Screenshots'])),
      MediaOrigin.unknown,
    );
    expect(MediaCatalog.origin(item('6', [])), MediaOrigin.unknown);
    expect(
      MediaCatalog.origin(item('7', ['DCIM', 'Camera']), isAppleMobile: true),
      MediaOrigin.unknown,
    );
    final telegramScreenshot = item('8', [
      'Telegram Files',
    ], name: 'Screenshot_2024-01-01.png');
    expect(MediaCatalog.origin(telegramScreenshot), MediaOrigin.screen);
    expect(MediaCatalog.isScreenshot(telegramScreenshot), isTrue);
    expect(
      MediaCatalog.isScreenshot(
        item('9', ['Telegram Files'], name: 'photo.png'),
      ),
      isFalse,
    );
  });

  test('resolves folder by provider identities and filters without changing selection', () {
    final a = item('a', ['DCIM', 'Camera']);
    final b = item('b', ['Download']);
    final missing = item('c', []);
    final catalog = MediaCatalog()..addAll([a, b, missing]);
    expect(catalog.sourceFolderKey(a), isNot(catalog.sourceFolderKey(b)));
    expect(catalog.sourceFolderKey(missing), isNull);
    expect(
      catalog
          .view(MediaCategory.folders, folderKey: catalog.sourceFolderKey(a))
          .items
          .map((e) => e.id),
      ['a'],
    );
    final filtered = catalog.view(
      MediaCategory.all,
      origins: {MediaOrigin.camera, MediaOrigin.unknown},
    );
    expect(filtered.items.map((e) => e.id).toSet(), {'a', 'c'});
    expect(catalog.view(MediaCategory.all).items.length, 3);
  });

  test('legacy origin filters reset while current filters persist', () async {
    SharedPreferences.setMockInitialValues({
      'gallery.origins': ['camera', 'downloaded', 'unknown'],
    });
    final legacy = AppearanceSettings();
    await legacy.load();
    expect(legacy.mediaOrigins, MediaOrigin.values.toSet());
    legacy.dispose();

    SharedPreferences.setMockInitialValues({
      'gallery.origins': ['camera', 'downloaded', 'unknown'],
      'gallery.origins.version': AppearanceSettings.mediaOriginsVersion,
    });
    final current = AppearanceSettings();
    await current.load();
    expect(current.mediaOrigins, {
      MediaOrigin.camera,
      MediaOrigin.downloaded,
      MediaOrigin.unknown,
    });
    current.dispose();
  });

  test('origin preferences persist, including an empty selection', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppearanceSettings();
    await settings.load();
    expect(settings.mediaOrigins, MediaOrigin.values.toSet());
    await settings.setMediaOrigins({MediaOrigin.camera, MediaOrigin.screen});
    final restored = AppearanceSettings();
    await restored.load();
    expect(restored.mediaOrigins, {MediaOrigin.camera, MediaOrigin.screen});
    await restored.setMediaOrigins({});
    final empty = AppearanceSettings();
    await empty.load();
    expect(empty.mediaOrigins, isEmpty);
    settings.dispose();
    restored.dispose();
    empty.dispose();
  });
}
