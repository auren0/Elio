import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

const storage = UsbFolder(id: 'storage', name: 'Internal storage');
const dcim = UsbFolder(id: 'dcim', name: 'DCIM');
const camera = UsbFolder(id: 'camera', name: 'Camera');
const pictures = UsbFolder(id: 'pictures', name: 'Pictures');
const screenshots = UsbFolder(id: 'screens', name: 'Screenshots');

UsbMedia item(
  String id, {
  String? name,
  bool video = false,
  List<UsbFolder> folders = const [],
  DateTime? authored,
  DateTime? created,
  DateTime? modified,
}) => UsbMedia(
  id: id,
  name: name ?? '$id.jpg',
  size: 1,
  video: video,
  folders: folders,
  authored: authored,
  created: created,
  modified: modified,
);

void main() {
  test('hides app-internal folders only and still reconciles the scan', () {
    const gs = UsbFolder(id: 'gs', name: '.gs_fs0');
    const android = UsbFolder(id: 'android', name: 'Android');
    const data = UsbFolder(id: 'data', name: 'data');
    const media = UsbFolder(id: 'media', name: 'media');
    final catalog = MediaCatalog()
      ..addAll([
        item('real', folders: [storage, pictures]),
        item('dot-name', name: '.2.jpg', folders: [storage, dcim, camera]),
        item('shot', folders: [storage, pictures, screenshots]),
        item('messenger', folders: [storage, android, media]),
        item('hidden', folders: [storage, pictures, gs]),
        item('private', folders: [storage, android, data]),
      ]);
    expect(catalog.count(MediaCategory.all), 4);
    expect(catalog.serviceCount, 2);
    expect(catalog.totalCount, 6);
    bool reconciled() => catalog.matchesScan(
      objectIds: {
        'real', 'dot-name', 'shot', 'messenger', 'hidden', 'private',
      },
      photos: 6,
      videos: 0,
    );
    expect(reconciled(), isTrue);
    catalog.showServiceFiles = true;
    expect(catalog.count(MediaCategory.all), 6);
    expect(catalog.view(MediaCategory.all).items, hasLength(6));
    expect(reconciled(), isTrue);
    catalog.showServiceFiles = false;
    expect(catalog.view(MediaCategory.all).items, hasLength(4));
  });

  test('filters real metadata without duplicating records or inventing screenshots', () {
    final catalog = MediaCatalog();
    final media = [
      item('camera', folders: [storage, dcim, camera]),
      item('shot', folders: [storage, pictures, screenshots]),
      item(
        'uncertain',
        folders: [
          storage,
          const UsbFolder(id: 'other', name: 'Screenshot ideas'),
        ],
      ),
      item('video', video: true, folders: [storage, pictures, screenshots]),
    ];
    catalog.addAll([...media, media.first]);
    expect(catalog.count(MediaCategory.all), 4);
    expect(catalog.count(MediaCategory.photos), 3);
    expect(catalog.count(MediaCategory.screenshots), 1);
    expect(catalog.count(MediaCategory.videos), 1);
    expect(catalog.view(MediaCategory.screenshots).items.single.id, 'shot');
    expect(catalog.view(MediaCategory.videos).items.single.id, 'video');
    expect(
      identical(
        catalog.view(MediaCategory.photos),
        catalog.view(MediaCategory.photos),
      ),
      isTrue,
    );
  });

  test(
    'iPhone DCIM media remains visible in All and Videos without origin filters',
    () {
      const apple = UsbFolder(id: 'apple', name: '100APPLE');
      final catalog = MediaCatalog()..isAppleMobile = true;
      catalog.addAll([
        for (var i = 0; i < 33; i++)
          item(
            'video-$i',
            name: 'IMG_$i.MOV',
            video: true,
            folders: [storage, dcim, apple],
          ),
        for (var i = 0; i < 15; i++)
          item(
            'shot-$i',
            name: 'IMG_$i.PNG',
            folders: [storage, dcim, screenshots],
          ),
        for (var i = 0; i < 948; i++)
          item(
            'photo-$i',
            name: 'IMG_$i.HEIC',
            folders: [storage, dcim, apple],
          ),
      ]);
      expect(catalog.count(MediaCategory.all), 996);
      expect(catalog.count(MediaCategory.videos), 33);
      expect(catalog.view(MediaCategory.all).items, hasLength(996));
      expect(catalog.view(MediaCategory.videos).items, hasLength(33));
      expect(catalog.originCount(MediaOrigin.unknown), 981);
      expect(catalog.originCount(MediaOrigin.screen), 15);
      // Excluding Unknown origin is what previously hid regular iPhone DCIM
      // media and left the Videos tab empty while its count stayed at 996/33.
      expect(
        catalog.view(MediaCategory.videos, origins: {MediaOrigin.screen}).items,
        isEmpty,
      );
    },
  );

  test(
    'discovers nested folders by identity and keeps duplicate names distinct',
    () {
      final catalog = MediaCatalog();
      const otherCamera = UsbFolder(id: 'other-camera', name: 'Camera');
      catalog.addAll([
        item('a', folders: [storage, dcim, camera]),
        item('b', folders: [storage, pictures, otherCamera]),
        item('c', folders: [storage, dcim]),
        item('unplaced'),
      ]);
      final root = catalog.view(MediaCategory.folders).folders.single;
      expect(root.name, 'Internal storage');
      expect(root.total, 3);
      final folders = catalog
          .view(MediaCategory.folders, folderKey: root.key)
          .folders;
      expect(folders.map((f) => f.name), ['DCIM', 'Pictures']);
      final dcimView = catalog.view(
        MediaCategory.folders,
        folderKey: folders.first.key,
      );
      expect(dcimView.items.single.id, 'c');
      expect(dcimView.folders.single.total, 1);
      final a = dcimView.folders.single;
      final b = catalog
          .view(MediaCategory.folders, folderKey: folders.last.key)
          .folders
          .single;
      expect(a.name, b.name);
      expect(a.key, isNot(b.key));
      expect(catalog.folderPath(a.key).map((folder) => folder.name), [
        'Internal storage',
        'DCIM',
        'Camera',
      ]);
      expect(
        catalog.view(MediaCategory.folders, folderKey: a.key).items.single.id,
        'a',
      );
      expect(
        catalog.view(MediaCategory.folders, folderKey: b.key).items.single.id,
        'b',
      );
      expect(catalog.count(MediaCategory.folders), 5);
    },
  );

  test(
    'groups by local calendar date and labels fallback sources separately',
    () {
      final catalog = MediaCatalog();
      final utc = DateTime.utc(2025, 12, 31, 23, 30);
      final local = utc.toLocal();
      catalog.addAll([
        item('authored', authored: utc),
        item(
          'created',
          created: DateTime(local.year, local.month, local.day, 12),
        ),
        item(
          'modified',
          modified: DateTime(local.year, local.month, local.day, 8),
        ),
        item('old', authored: DateTime(2020, 1, 2)),
        item('unknown', authored: DateTime(1)),
      ]);
      final groups = catalog.view(MediaCategory.all).groups;
      expect(groups.take(3).map((g) => g.kind), [
        MediaDateKind.authored,
        MediaDateKind.created,
        MediaDateKind.modified,
      ]);
      expect(groups.first.day, DateTime(local.year, local.month, local.day));
      expect(groups.last.kind, MediaDateKind.unknown);
      expect(groups.last.day, isNull);
    },
  );

  test('rejects malformed or invalid dates rather than normalizing them', () {
    expect(parseUsbDate('2024-02-29T23:45:00'), isNotNull);
    expect(parseUsbDate('2023-02-29T10:00:00'), isNull);
    expect(parseUsbDate('2024-13-10T10:00:00'), isNull);
    expect(parseUsbDate('1601-01-01T00:00:00'), isNull);
    expect(parseUsbDate('not-a-date'), isNull);
    expect(parseUsbDate('2024-01-01T24:00:00'), isNull);
    expect(parseUsbDate('2024-01-01T12:00:00+25:00'), isNull);
    expect(parseUsbDate('2024-01-01T12:00:00Z')!.isUtc, isTrue);
  });

  test('classifies reliable screenshot folders and filename indicators', () {
    const download = UsbFolder(id: 'download', name: 'Download');
    const telegram = UsbFolder(id: 'telegram', name: 'Telegram Files');
    final catalog = MediaCatalog();
    catalog.addAll([
      item(
        'android-pictures',
        name: 'random.png',
        folders: [storage, pictures, screenshots],
      ),
      item(
        'android-dcim',
        name: 'random.jpg',
        folders: [storage, dcim, screenshots],
      ),
      item(
        'telegram-prefix',
        name: 'Screenshot_2024-07-15-00-59-33-743_com.miui.notes.jpg',
        folders: [storage, telegram],
      ),
      item(
        'telegram-suffix',
        name: '241026_17h39m19s_screenshot.png',
        folders: [storage, telegram],
      ),
      item(
        'screenshot-from',
        name: 'Screenshot from 2024-10-11 19-00-36.png',
        folders: [storage, telegram],
      ),
      item(
        'screenshot-numbered',
        name: 'Screenshot (1).png',
        folders: [storage, telegram],
      ),
      item(
        'screenshot-heic',
        name: 'Screenshot_2025.HEIC',
        folders: [storage, telegram],
      ),
      item(
        'screenshot-russian',
        name: 'Снимок экрана_2024.png',
        folders: [storage, telegram],
      ),
      item(
        'iphone-folder',
        name: 'IMG_0001.HEIC',
        folders: [storage, dcim, screenshots],
      ),
      item(
        'regular-camera',
        name: 'photo.png',
        folders: [storage, dcim, camera],
      ),
      item(
        'regular-telegram',
        name: 'preview.png',
        folders: [storage, telegram],
      ),
      item(
        'not-screenshot',
        name: 'my_screenshot_idea.png',
        folders: [storage, telegram],
      ),
      item(
        'iphone-no-folder',
        name: 'IMG_0002.HEIC',
        folders: [storage, dcim, camera],
      ),
      item(
        'recording',
        name: 'Screenshot_2024.mp4',
        video: true,
        folders: [storage, telegram],
      ),
      item('download', name: 'download.jpg', folders: [storage, download]),
    ]);

    expect(catalog.count(MediaCategory.screenshots), 9);
    expect(
      catalog.view(MediaCategory.screenshots).items.map((entry) => entry.id),
      containsAll([
        'android-pictures',
        'android-dcim',
        'telegram-prefix',
        'telegram-suffix',
        'screenshot-from',
        'screenshot-numbered',
        'screenshot-heic',
        'screenshot-russian',
        'iphone-folder',
      ]),
    );
    expect(catalog.view(MediaCategory.screenshots).items, hasLength(9));
    expect(catalog.count(MediaCategory.photos), 14);
    expect(catalog.count(MediaCategory.videos), 1);
    expect(
      MediaCatalog.origin(
        item(
          'origin-screen',
          name: 'Screenshot_2024.png',
          folders: [storage, telegram],
        ),
      ),
      MediaOrigin.screen,
    );
    expect(
      MediaCatalog.origin(
        item(
          'origin-camera',
          name: 'photo.png',
          folders: [storage, dcim, camera],
        ),
      ),
      MediaOrigin.camera,
    );
    expect(
      MediaCatalog.origin(
        item(
          'origin-download',
          name: 'download.jpg',
          folders: [storage, download],
        ),
      ),
      MediaOrigin.downloaded,
    );
  });

  test('invalidates screenshot classification when the catalog is rebuilt', () {
    final catalog = MediaCatalog();
    catalog.addAll([
      item('same', name: 'photo.png', folders: [storage, pictures]),
    ]);
    expect(catalog.count(MediaCategory.screenshots), 0);
    catalog.clear();
    catalog.addAll([
      item(
        'same',
        name: 'Screenshot_2026-01-01.png',
        folders: [storage, pictures],
      ),
    ]);
    expect(catalog.count(MediaCategory.screenshots), 1);
    expect(catalog.view(MediaCategory.screenshots).items.single.id, 'same');
  });

  test('clearing the catalog discards cached dates for reused object IDs', () {
    final catalog = MediaCatalog();
    catalog.addAll([item('same', created: DateTime(2020, 1, 2))]);
    expect(
      catalog.view(MediaCategory.all).groups.single.day,
      DateTime(2020, 1, 2),
    );
    catalog.clear();
    catalog.addAll([item('same', created: DateTime(2026, 2, 3))]);
    expect(
      catalog.view(MediaCategory.all).groups.single.day,
      DateTime(2026, 2, 3),
    );
  });

  test('indexes thousands of items and reuses cached filtered views', () {
    final catalog = MediaCatalog();
    catalog.addAll(
      List.generate(
        12000,
        (i) => item(
          'file-$i',
          folders: [storage, dcim, camera],
          created: DateTime(2020 + i % 7, 1 + i % 12, 1 + i % 28),
        ),
      ),
    );
    expect(catalog.count(MediaCategory.all), 12000);
    final first = catalog.view(MediaCategory.photos);
    expect(first.items, hasLength(12000));
    expect(first.groups, isNotEmpty);
    expect(identical(first, catalog.view(MediaCategory.photos)), isTrue);
    catalog.addAll([item('new')]);
    expect(catalog.view(MediaCategory.photos).items, hasLength(12001));
  });
}
