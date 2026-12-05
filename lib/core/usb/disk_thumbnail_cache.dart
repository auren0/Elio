import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'usb_media_provider.dart';

/// Stores only versioned device thumbnails, never source media.
class DiskThumbnailCache {
  DiskThumbnailCache({
    Future<Directory> Function()? directory,
    this.maxBytes = 128 * 1024 * 1024,
  }) : _directory = directory ?? _defaultDirectory;
  final Future<Directory> Function() _directory;
  final int maxBytes;
  static Future<Directory> _defaultDirectory() async => Directory(
    '${(await getApplicationCacheDirectory()).path}${Platform.pathSeparator}usb_thumbnails_v1',
  );
  Future<void> _tail = Future.value();
  final Map<String, (int, DateTime)> _entries = {};
  int _total = 0;
  bool _loaded = false;

  static String? key(UsbDevice device, UsbMedia item) {
    if (item.modified == null || item.size == null) return null;
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              item.video
                  ? 'video-v2'
                  : device.isAppleMobile &&
                        RegExp(
                          r'\.hei[cf]$',
                          caseSensitive: false,
                        ).hasMatch(item.name)
                  ? 'apple-heic-v2'
                  : 'v1',
              device.id,
              item.id,
              item.name,
              item.size,
              item.modified!.toIso8601String(),
              item.created?.toIso8601String(),
              item.authored?.toIso8601String(),
              item.video,
              item.folders.map((folder) => [folder.id, folder.name]).toList(),
            ]),
          ),
        )
        .toString();
  }

  Future<T> _serial<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Directory> _load() async {
    final dir = await _directory();
    await dir.create(recursive: true);
    if (!_loaded) {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is! File) continue;
        final name = entry.uri.pathSegments.last;
        if (!RegExp(r'^[a-f0-9]{64}\.thumb$').hasMatch(name)) continue;
        try {
          final stat = await entry.stat();
          _entries[name] = (stat.size, stat.modified);
          _total += stat.size;
        } on FileSystemException {
          continue;
        }
      }
      _loaded = true;
      await _evict(dir);
    }
    return dir;
  }

  Future<Uint8List?> read(String key) => _serial(() async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw ArgumentError('Invalid cache key');
    }
    final dir = await _load();
    final name = '$key.thumb';
    if (!_entries.containsKey(name)) return null;
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    try {
      final size = await file.length();
      if (size <= 32 || size > 1024 * 1024 + 32) {
        throw const FormatException('Invalid thumbnail size');
      }
      final data = await file.readAsBytes();
      if (data.length != size || data.length <= 32) {
        throw const FormatException('Incomplete thumbnail');
      }
      final body = Uint8List.sublistView(data, 32);
      final digest = sha256.convert(body).bytes;
      for (var i = 0; i < 32; i++) {
        if (data[i] != digest[i]) {
          throw const FormatException('Corrupt thumbnail');
        }
      }
      final now = DateTime.now();
      await file.setLastModified(now);
      _total += size - _entries[name]!.$1;
      _entries[name] = (size, now);
      return body;
    } on FileSystemException {
      _removeEntry(name);
      return null;
    } on FormatException {
      try {
        await file.delete();
      } on FileSystemException {
        // Another process may already have removed the cache file.
      }
      _removeEntry(name);
      return null;
    }
  });

  void _removeEntry(String name) {
    final old = _entries.remove(name);
    if (old != null) _total -= old.$1;
  }

  Future<void> remove(String key) => _serial(() async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw ArgumentError('Invalid cache key');
    }
    final dir = await _load();
    final name = '$key.thumb';
    try {
      await File('${dir.path}${Platform.pathSeparator}$name').delete();
    } on FileSystemException {
      // The cache entry may already have disappeared.
    }
    _removeEntry(name);
  });

  Future<void> _evict(Directory dir) async {
    if (_total <= maxBytes) return;
    final oldest = _entries.entries.toList()
      ..sort((a, b) => a.value.$2.compareTo(b.value.$2));
    for (final entry in oldest) {
      if (_total <= maxBytes) break;
      try {
        await File('${dir.path}${Platform.pathSeparator}${entry.key}').delete();
        _removeEntry(entry.key);
      } on FileSystemException {
        continue;
      }
    }
  }

  Future<void> write(String key, Uint8List bytes) => _serial(() async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw ArgumentError('Invalid cache key');
    }
    if (bytes.isEmpty ||
        bytes.length > 1024 * 1024 ||
        maxBytes < bytes.length + 32) {
      return;
    }
    final dir = await _load();
    final name = '$key.thumb';
    final dest = File('${dir.path}${Platform.pathSeparator}$name');
    final temp = File('${dest.path}.${Random.secure().nextInt(1 << 32)}.tmp');
    try {
      final data = BytesBuilder(copy: false)
        ..add(sha256.convert(bytes).bytes)
        ..add(bytes);
      await temp.writeAsBytes(data.takeBytes(), flush: true);
      await temp.rename(dest.path);
      _removeEntry(name);
      final now = DateTime.now();
      _entries[name] = (bytes.length + 32, now);
      _total += bytes.length + 32;
      await _evict(dir);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  });
}
