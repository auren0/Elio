import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'heic_media.dart';
import 'usb_media_provider.dart';
import '../transfers/file_integrity.dart';

const _markerText = 'Elio external viewer staging v1';
const _defaultMaxBytes = 512 * 1024 * 1024;
final _stageFilePattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9 ._-]{0,79}\.(?:heic|heif)(?:\.partial)?$',
  caseSensitive: false,
);

Directory externalStagingRoot() => Directory(
  '${Directory.systemTemp.path}${Platform.pathSeparator}elio_external_viewer_staging_v1',
);

enum ExternalStageFailure {
  cancelled,
  readFailed,
  diskFull,
  tooLarge,
  incomplete,
  stagingFailed,
}

class ExternalStageException implements Exception {
  const ExternalStageException(this.kind, this.message);
  final ExternalStageFailure kind;
  final String message;
  @override
  String toString() => message;
}

ExternalStageFailure classifyExternalStageWriteError(Object error) {
  if (error is FileSystemException) {
    final code = error.osError?.errorCode;
    if (code == 112 || code == 28) return ExternalStageFailure.diskFull;
  }
  return ExternalStageFailure.stagingFailed;
}

class ExternalMediaStage {
  const ExternalMediaStage({required this.file, required this.directory});
  final File file;
  final Directory directory;
}

/// Stages a HEIC/HEIF original outside the import destination and keeps it so
/// an external Windows application can continue reading it after Elio closes.
class ExternalMediaStager {
  ExternalMediaStager(
    this.provider,
    this.device,
    this.item, {
    Directory? root,
    this.maxBytes = _defaultMaxBytes,
    this.localOriginal,
  }) : root = root ?? externalStagingRoot();

  final UsbMediaProvider provider;
  final UsbDevice device;
  final UsbMedia item;
  final Directory root;
  final int maxBytes;

  /// Already-completed private ViewerStage file; never a device path. Keeps
  /// fallback opening from rereading USB after a purely local decoder failure.
  final File? localOriginal;

  bool _cancelled = false;
  StreamIterator<List<int>>? _iterator;
  Future<void>? _readerCancellation;
  Future<void> _cancelReader() => _readerCancellation ??=
      _iterator?.cancel().catchError((Object _) {}) ?? Future<void>.value();
  RandomAccessFile? _ownerLock;

  void cancel() {
    _cancelled = true;
    if (_iterator != null) unawaited(_cancelReader());
  }

  Future<ExternalMediaStage> stage({
    void Function(int received, int? total)? onProgress,
  }) async {
    if (item.size != null && item.size! > maxBytes) {
      throw const ExternalStageException(
        ExternalStageFailure.tooLarge,
        'The HEIC file is larger than the temporary staging limit.',
      );
    }
    if (_cancelled) {
      throw const ExternalStageException(
        ExternalStageFailure.cancelled,
        'Cancelled.',
      );
    }
    await root.create(recursive: true);
    try {
      await cleanupStaleExternalStages(root);
    } on FileSystemException {
      // Failure to inspect old stages must not prevent staging a new file.
    }
    if (_cancelled) {
      throw const ExternalStageException(
        ExternalStageFailure.cancelled,
        'Cancelled.',
      );
    }

    final expected = item.size;
    final key = _stageKey();
    final name = sanitizeExternalMediaName(item.name);
    final cachedDirectory = Directory(
      '${root.path}${Platform.pathSeparator}external_$key',
    );
    final cachedFile = File(
      '${cachedDirectory.path}${Platform.pathSeparator}$name',
    );
    if (await _isReusable(cachedDirectory, cachedFile)) {
      if (_cancelled) {
        throw const ExternalStageException(
          ExternalStageFailure.cancelled,
          'Cancelled.',
        );
      }
      return ExternalMediaStage(file: cachedFile, directory: cachedDirectory);
    }

    final directory = await _prepareDirectory(cachedDirectory);
    final file = File('${directory.path}${Platform.pathSeparator}$name');
    final partial = File('${file.path}.partial');
    RandomAccessFile? output;
    try {
      _ownerLock = await _markStage(directory);
      if (_cancelled) {
        throw const ExternalStageException(
          ExternalStageFailure.cancelled,
          'Cancelled.',
        );
      }
      try {
        output = await partial.open(mode: FileMode.write);
      } catch (error) {
        throw ExternalStageException(
          classifyExternalStageWriteError(error),
          'Could not write the staged HEIC file.',
        );
      }
      final local = localOriginal;
      if (local != null &&
          (expected == null ||
              await FileSystemEntity.type(local.path, followLinks: false) !=
                  FileSystemEntityType.file ||
              await local.length() != expected)) {
        throw const ExternalStageException(
          ExternalStageFailure.incomplete,
          'The phone returned an incomplete HEIC file.',
        );
      }
      final iterator = _iterator = StreamIterator(
        local?.openRead() ?? provider.original(device, item),
      );
      var total = 0;
      while (true) {
        bool hasNext;
        try {
          hasNext = await iterator.moveNext();
        } catch (_) {
          if (_cancelled) {
            throw const ExternalStageException(
              ExternalStageFailure.cancelled,
              'Cancelled.',
            );
          }
          throw const ExternalStageException(
            ExternalStageFailure.readFailed,
            'The phone could not provide this HEIC file.',
          );
        }
        if (_cancelled) {
          throw const ExternalStageException(
            ExternalStageFailure.cancelled,
            'Cancelled.',
          );
        }
        if (!hasNext) break;
        final chunk = iterator.current;
        total += chunk.length;
        if (expected != null && total > expected) {
          throw const ExternalStageException(
            ExternalStageFailure.incomplete,
            'The phone returned an incomplete HEIC file.',
          );
        }
        if (total > maxBytes) {
          throw const ExternalStageException(
            ExternalStageFailure.tooLarge,
            'The HEIC file is larger than the temporary staging limit.',
          );
        }
        try {
          await output.writeFrom(chunk);
        } catch (error) {
          throw ExternalStageException(
            classifyExternalStageWriteError(error),
            'Could not write the staged HEIC file.',
          );
        }
        onProgress?.call(total, expected);
      }
      if (_cancelled) {
        throw const ExternalStageException(
          ExternalStageFailure.cancelled,
          'Cancelled.',
        );
      }
      if (expected != null && total != expected) {
        throw const ExternalStageException(
          ExternalStageFailure.incomplete,
          'The phone returned an incomplete HEIC file.',
        );
      }
      await output.flush();
      await output.close();
      output = null;
      final hash = await sha256File(
        partial,
        checkCancelled: () {
          if (_cancelled) {
            throw const ExternalStageException(
              ExternalStageFailure.cancelled,
              'Cancelled.',
            );
          }
        },
      );
      await File('${directory.path}${Platform.pathSeparator}.elio-sha256')
          .writeAsString(hash, flush: true);
      if (_cancelled) {
        throw const ExternalStageException(
          ExternalStageFailure.cancelled,
          'Cancelled.',
        );
      }
      try {
        await partial.rename(file.path);
      } on FileSystemException catch (error) {
        throw ExternalStageException(
          classifyExternalStageWriteError(error),
          'Could not write the staged HEIC file.',
        );
      }
      await _ownerLock?.close();
      _ownerLock = null;
      return ExternalMediaStage(file: file, directory: directory);
    } catch (error) {
      await output?.close();
      output = null;
      await _ownerLock?.close();
      _ownerLock = null;
      try {
        if (!await file.exists()) await _removeOwnedStage(directory);
      } on FileSystemException {
        // A stale partial is cleaned up on a future launch.
      }
      if (error is ExternalStageException) rethrow;
      if (_cancelled) {
        throw const ExternalStageException(
          ExternalStageFailure.cancelled,
          'Cancelled.',
        );
      }
      throw const ExternalStageException(
        ExternalStageFailure.stagingFailed,
        'Could not prepare the HEIC file.',
      );
    } finally {
      await _cancelReader();
      _iterator = null;
    }
  }

  String _stageKey() {
    final identity = [
      device.id,
      item.persistentId ?? item.id,
      item.name,
      item.size?.toString() ?? '',
      item.modified?.toUtc().toIso8601String() ?? '',
      item.created?.toUtc().toIso8601String() ?? '',
      item.authored?.toUtc().toIso8601String() ?? '',
    ].join('\u0000');
    return sha256.convert(utf8.encode(identity)).toString();
  }

  Future<bool> _isReusable(Directory directory, File file) async {
    if (item.size == null) return false;
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    if (!await _hasMarker(directory)) return false;
    try {
      final digest = File(
        '${directory.path}${Platform.pathSeparator}.elio-sha256',
      );
      if (await file.length() != item.size ||
          await FileSystemEntity.type(digest.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await digest.length() != 64) {
        return false;
      }
      return await sha256File(file) == await digest.readAsString();
    } on FileSystemException {
      return false;
    }
  }

  Future<Directory> _prepareDirectory(Directory cached) async {
    final type = await FileSystemEntity.type(cached.path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      if (await _removeOwnedStage(cached)) {
        await cached.create(recursive: true);
        return cached;
      }
      return root.createTemp('external_');
    }
    if (type != FileSystemEntityType.notFound) {
      return root.createTemp('external_');
    }
    await cached.create(recursive: true);
    return cached;
  }

  Future<bool> _hasMarker(Directory directory) async {
    final marker = File(
      '${directory.path}${Platform.pathSeparator}.elio-owner',
    );
    try {
      if (await FileSystemEntity.type(marker.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      return await marker.exists() &&
          await marker.readAsString() == _markerText;
    } on FileSystemException {
      return false;
    }
  }

  Future<RandomAccessFile> _markStage(Directory directory) async {
    final marker = File(
      '${directory.path}${Platform.pathSeparator}.elio-owner',
    );
    await marker.writeAsString(_markerText, flush: true);
    final lock = await marker.open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
      return lock;
    } catch (_) {
      await lock.close();
      rethrow;
    }
  }

  Future<bool> _removeOwnedStage(Directory directory) async {
    if (!await _hasMarker(directory)) return false;
    final marker = File(
      '${directory.path}${Platform.pathSeparator}.elio-owner',
    );
    RandomAccessFile? lock;
    try {
      final children = await directory.list(followLinks: false).toList();
      if (children.any(
        (child) =>
            child is! File ||
            (child.path != marker.path &&
                child.uri.pathSegments.last != '.elio-sha256' &&
                !_stageFilePattern.hasMatch(child.uri.pathSegments.last)),
      )) {
        return false;
      }
      lock = await marker.open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      for (final child in children) {
        if (child.path != marker.path) await child.delete();
      }
      await lock.unlock();
      await lock.close();
      lock = null;
      await marker.delete();
      await directory.delete();
      return true;
    } on FileSystemException {
      return false;
    } finally {
      await lock?.close();
    }
  }
}

/// Removes only old, marked directories created by Elio. Files still held open
/// by an external application are left untouched.
Future<void> cleanupStaleExternalStages(Directory root, {DateTime? now}) async {
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return;
  }
  final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 1));
  await for (final entry in root.list(followLinks: false)) {
    if (entry is! Directory ||
        !RegExp(r'^external_[A-Za-z0-9]+$')
            .hasMatch(entry.uri.pathSegments.where((s) => s.isNotEmpty).last)) {
      continue;
    }
    RandomAccessFile? lock;
    try {
      final children = await entry.list(followLinks: false).toList();
      final marker = File('${entry.path}${Platform.pathSeparator}.elio-owner');
      if (children.isEmpty ||
          children.length > 3 ||
          children.any(
            (child) =>
                child is! File ||
                (child.path != marker.path &&
                    child.uri.pathSegments.last != '.elio-sha256' &&
                    !_stageFilePattern.hasMatch(child.uri.pathSegments.last)),
          )) {
        continue;
      }
      if (!await marker.exists() ||
          await marker.readAsString() != _markerText ||
          !(await marker.lastModified()).isBefore(cutoff)) {
        continue;
      }
      lock = await marker.open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      var removed = true;
      for (final child in children) {
        if (child.path == marker.path) continue;
        try {
          await child.delete();
        } on FileSystemException {
          removed = false;
          break;
        }
      }
      if (!removed) continue;
      await lock.unlock();
      await lock.close();
      lock = null;
      await marker.delete();
      await entry.delete();
    } on FileSystemException {
      // Active, changed or inaccessible entries are left untouched.
    } finally {
      await lock?.close();
    }
  }
}
