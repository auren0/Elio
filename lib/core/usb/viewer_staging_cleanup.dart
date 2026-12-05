import 'dart:io';

const _marker = 'Elio viewer staging v1';

/// Only removes old, marked directories of the exact shape created by Elio.
Future<void> cleanupStaleViewerStages(Directory root, {DateTime? now}) async {
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return;
  }
  final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 1));
  await for (final entry in root.list(followLinks: false)) {
    if (entry is! Directory ||
        !RegExp(r'^viewer_[a-zA-Z0-9]+$')
            .hasMatch(entry.uri.pathSegments.where((s) => s.isNotEmpty).last)) {
      continue;
    }
    RandomAccessFile? lock;
    try {
      final children = await entry.list(followLinks: false).toList();
      final marker = File('${entry.path}${Platform.pathSeparator}.elio-owner');
      if (children.isEmpty ||
          children.length > 2 ||
          children.any(
            (child) =>
                child is! File ||
                (child.path != marker.path &&
                    !RegExp(r'^media(?:\.[a-zA-Z0-9]{1,8})?$')
                        .hasMatch(child.uri.pathSegments.last)),
          )) {
        continue;
      }
      if (!await marker.exists() ||
          await marker.length() != _marker.length ||
          await marker.readAsString() != _marker ||
          !(await marker.lastModified()).isBefore(cutoff)) {
        continue;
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
      await entry.delete();
    } on FileSystemException {
      // Active, changed or inaccessible entries are left untouched.
    } on FormatException {
      // Unrecognized marker contents are not ours to remove.
    } finally {
      if (lock != null) await lock.close();
    }
  }
}

Future<RandomAccessFile> markViewerStage(Directory stage) async {
  final marker = File('${stage.path}${Platform.pathSeparator}.elio-owner');
  await marker.writeAsString(_marker, flush: true);
  final lock = await marker.open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.exclusive);
    return lock;
  } catch (_) {
    await lock.close();
    rethrow;
  }
}
