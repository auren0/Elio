import 'dart:convert';

import 'usb_media_provider.dart';

enum MediaCategory { all, photos, screenshots, videos, folders }

enum MediaOrigin { camera, downloaded, screen, unknown }

const _screenshotFolders = {
  'screenshots',
  'screenshot',
  'screen shots',
  'screen shot',
  'screen captures',
  'screen capture',
  'screen_captures',
  'screen_capture',
  'скриншоты',
  'скриншот',
  'снимки экрана',
  'снимок экрана',
};

const _screenRecordingFolders = {
  'screen recordings',
  'screen recording',
  'screenrecords',
  'записи экрана',
};

final _screenshotFilename = RegExp(
  r'^(?:screenshot|screen[ _-]?(?:shot|capture)|screencap|скриншот|снимок[ _-]?экрана)(?:$|[ _.\-(])'
  r'|(?:^|[ _.\-])(?:screenshot|screen[ _-]?shot|screencap|скриншот|снимок[ _-]?экрана)(?:\.[a-z0-9]{1,8})?$',
  caseSensitive: false,
);

bool _hasScreenshotFilename(String value) {
  final base = value.split(RegExp(r'[/\\]')).last.trim();
  return _screenshotFilename.hasMatch(base);
}

enum MediaDateKind { authored, created, modified, unknown }

class MediaDateGroup {
  const MediaDateGroup(this.day, this.kind, this.items);
  final DateTime? day;
  final MediaDateKind kind;
  final List<UsbMedia> items;
}

class MediaFolder {
  MediaFolder({required this.key, required this.name, required this.parentKey});
  final String key;
  final String name;
  final String? parentKey;
  final List<UsbMedia> directMedia = [];
  final List<MediaFolder> children = [];
  int total = 0;
}

class MediaView {
  const MediaView({
    required this.items,
    required this.groups,
    required this.folders,
  });
  final List<UsbMedia> items;
  final List<MediaDateGroup> groups;
  final List<MediaFolder> folders;
}

class _DatedMedia {
  _DatedMedia(this.item) {
    for (final (value, source) in [
      (item.authored, MediaDateKind.authored),
      (item.created, MediaDateKind.created),
      (item.modified, MediaDateKind.modified),
    ]) {
      if (value == null || value.year < 1900 || value.year > 2100) continue;
      final local = value.toLocal();
      day = DateTime(local.year, local.month, local.day);
      kind = source;
      timestamp = value;
      break;
    }
  }
  final UsbMedia item;
  DateTime? day;
  DateTime? timestamp;
  MediaDateKind kind = MediaDateKind.unknown;
}

/// Indexes references to media once; tab changes use cached views and do not
/// contact the device. Folder keys include every ancestor's WPD object ID.
class MediaCatalog {
  /// Every accepted object, including service files that are not shown.
  final List<UsbMedia> _all = [];
  final List<UsbMedia> _items = [];
  final Map<String, _DatedMedia> _dated = {};
  final Set<String> _ids = {};
  final Map<String, MediaFolder> _folders = {};
  final List<MediaFolder> _roots = [];
  final Map<String, MediaView> _views = {};
  int _photos = 0, _screenshots = 0, _videos = 0;
  bool _isAppleMobile = false;
  bool get isAppleMobile => _isAppleMobile;
  set isAppleMobile(bool value) {
    if (_isAppleMobile == value) return;
    _isAppleMobile = value;
    _views.clear();
  }

  bool _showServiceFiles = false;
  bool get showServiceFiles => _showServiceFiles;
  set showServiceFiles(bool value) {
    if (_showServiceFiles == value) return;
    _showServiceFiles = value;
    _resetIndex();
    _all.forEach(_index);
  }

  int get totalCount => _all.length;
  int get serviceCount => _all.where(isServiceFile).length;

  /// App-internal storage: anything below a dot-prefixed folder, or below
  /// `Android/data` at a storage root. File names are deliberately ignored, and
  /// `Android/media` (messenger photos) is not matched.
  static bool isServiceFile(UsbMedia item) {
    final names = item.folders.map((f) => f.name.trim().toLowerCase()).toList();
    return names.any((name) => name.startsWith('.')) ||
        (names.length > 2 && names[1] == 'android' && names[2] == 'data');
  }

  static MediaOrigin origin(UsbMedia item, {bool isAppleMobile = false}) {
    final names = item.folders.map((f) => f.name.trim().toLowerCase()).toList();
    const downloads = {'download', 'downloads', 'загрузки', 'загрузка'};
    final matches = <MediaOrigin>{
      if (names.any(downloads.contains)) MediaOrigin.downloaded,
      if (names.any(_screenshotFolders.contains) ||
          names.any(_screenRecordingFolders.contains) ||
          (!item.video &&
              (_hasScreenshotFilename(item.name) ||
                  item.captureMetadataScreenshot)))
        MediaOrigin.screen,
      if (!isAppleMobile &&
          names.length > 1 &&
          List.generate(
            names.length - 1,
            (i) => i,
          ).any((i) => names[i] == 'dcim' && names[i + 1] == 'camera'))
        MediaOrigin.camera,
    };
    return matches.length == 1 ? matches.single : MediaOrigin.unknown;
  }

  String? sourceFolderKey(UsbMedia item) {
    if (item.folders.isEmpty || item.folders.any((f) => f.id.isEmpty)) {
      return null;
    }
    final key = jsonEncode(item.folders.map((f) => f.id).toList());
    return _folders[key]?.directMedia.any((entry) => entry.id == item.id) ==
            true
        ? key
        : null;
  }

  int count(MediaCategory category) => switch (category) {
    MediaCategory.all => _items.length,
    MediaCategory.photos => _photos,
    MediaCategory.screenshots => _screenshots,
    MediaCategory.videos => _videos,
    MediaCategory.folders => _folders.length,
  };

  int unfilteredItemCount(MediaCategory category, {String? folderKey}) =>
      category == MediaCategory.folders
      ? (folder(folderKey)?.directMedia.length ?? 0)
      : count(category);

  int originCount(
    MediaOrigin target, {
    MediaCategory category = MediaCategory.all,
    String? folderKey,
  }) {
    final effectiveFolderKey = category == MediaCategory.folders
        ? folderKey
        : null;
    final node = folder(effectiveFolderKey);
    final Iterable<UsbMedia> source = switch (category) {
      MediaCategory.all => _items,
      MediaCategory.photos => _items.where((item) => !item.video),
      MediaCategory.screenshots => _items.where(isScreenshot),
      MediaCategory.videos => _items.where((item) => item.video),
      MediaCategory.folders => node?.directMedia ?? const <UsbMedia>[],
    };
    var total = 0;
    for (final item in source) {
      if (origin(item, isAppleMobile: _isAppleMobile) == target) total++;
    }
    return total;
  }

  /// Reconcile identities and both media kinds, independently of gallery filters.
  bool matchesScan({
    required Set<String> objectIds,
    required int photos,
    required int videos,
  }) =>
      _all.length == objectIds.length &&
      _ids.length == objectIds.length &&
      _ids.containsAll(objectIds) &&
      _all.where((item) => !item.video).length == photos &&
      _all.where((item) => item.video).length == videos;

  static bool isScreenshot(UsbMedia item) {
    if (item.video) return false;
    return item.folders.any(
          (folder) =>
              _screenshotFolders.contains(folder.name.trim().toLowerCase()),
        ) ||
        _hasScreenshotFilename(item.name) ||
        item.captureMetadataScreenshot;
  }

  void clear() {
    _all.clear();
    _ids.clear();
    _showServiceFiles = false;
    _resetIndex();
  }

  void _resetIndex() {
    _items.clear();
    _dated.clear();
    _folders.clear();
    _roots.clear();
    _views.clear();
    _photos = 0;
    _screenshots = 0;
    _videos = 0;
  }

  void addAll(Iterable<UsbMedia> additions) {
    var changed = false;
    for (final item in additions) {
      if (!_ids.add(item.id)) continue;
      changed = true;
      _all.add(item);
      _index(item);
    }
    if (changed) _views.clear();
  }

  void _index(UsbMedia item) {
    if (!_showServiceFiles && isServiceFile(item)) return;
    _items.add(item);
    _dated[item.id] = _DatedMedia(item);
    if (item.video) {
      _videos++;
    } else {
      _photos++;
    }
    if (isScreenshot(item)) _screenshots++;
    final ids = <String>[];
    MediaFolder? parent;
    for (final folder in item.folders) {
      ids.add(folder.id);
      final key = jsonEncode(ids);
      final existing = _folders[key];
      final node =
          existing ??
          MediaFolder(key: key, name: folder.name, parentKey: parent?.key);
      if (existing == null) {
        _folders[key] = node;
        if (parent == null) {
          _roots.add(node);
        } else {
          parent.children.add(node);
        }
      }
      node.total++;
      parent = node;
    }
    parent?.directMedia.add(item);
  }

  MediaFolder? folder(String? key) => key == null ? null : _folders[key];

  List<MediaFolder> folderPath(String? key) {
    final path = <MediaFolder>[];
    var current = folder(key);
    while (current != null) {
      path.add(current);
      current = folder(current.parentKey);
    }
    return path.reversed.toList(growable: false);
  }

  MediaView view(
    MediaCategory category, {
    String? folderKey,
    Set<MediaOrigin>? origins,
  }) {
    final effectiveFolderKey = category == MediaCategory.folders
        ? folderKey
        : null;
    final selectedOrigins = origins ?? MediaOrigin.values.toSet();
    final mask = MediaOrigin.values
        .where(selectedOrigins.contains)
        .map((e) => e.index)
        .join(',');
    final cacheKey = jsonEncode([
      category.name,
      effectiveFolderKey,
      mask,
      _isAppleMobile,
    ]);
    return _views.putIfAbsent(cacheKey, () {
      final node = folder(effectiveFolderKey);
      final folders = category != MediaCategory.folders
          ? <MediaFolder>[]
          : [
              ...(node?.children ??
                  (effectiveFolderKey == null ? _roots : <MediaFolder>[])),
            ];
      folders.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      final source = switch (category) {
        MediaCategory.all => _items,
        MediaCategory.photos => _items.where((item) => !item.video),
        MediaCategory.screenshots => _items.where(isScreenshot),
        MediaCategory.videos => _items.where((item) => item.video),
        MediaCategory.folders => node?.directMedia ?? <UsbMedia>[],
      };
      final dated =
          source
              .where(
                (item) => selectedOrigins.contains(
                  origin(item, isAppleMobile: isAppleMobile),
                ),
              )
              .map((item) => _dated[item.id]!)
              .toList()
            ..sort(_compareMedia);
      final sorted = dated.map((entry) => entry.item).toList(growable: false);
      final groups = <MediaDateGroup>[];
      for (final entry in dated) {
        final day = entry.day;
        final kind = entry.kind;
        if (groups.isEmpty ||
            groups.last.day != day ||
            groups.last.kind != kind) {
          groups.add(MediaDateGroup(day, kind, <UsbMedia>[]));
        }
        groups.last.items.add(entry.item);
      }
      return MediaView(items: sorted, groups: groups, folders: folders);
    });
  }

  static int _compareMedia(_DatedMedia a, _DatedMedia b) {
    final dayA = a.day, dayB = b.day;
    if (dayA == null && dayB != null) return 1;
    if (dayA != null && dayB == null) return -1;
    if (dayA != null && dayB != null) {
      final dateOrder = dayB.compareTo(dayA);
      if (dateOrder != 0) return dateOrder;
      final kindOrder = a.kind.index.compareTo(b.kind.index);
      if (kindOrder != 0) return kindOrder;
      final timeOrder = b.timestamp!.compareTo(a.timestamp!);
      if (timeOrder != 0) return timeOrder;
    }
    return a.item.id.compareTo(b.item.id);
  }
}
