import 'dart:async';
import 'dart:io';

import 'usb_media_provider.dart';
import 'viewer_staging_cleanup.dart';

/// The USB original could not be read; independent of preview/codec failures.
class UsbOriginalUnavailable extends FileSystemException {
  const UsbOriginalUnavailable([this.cause])
    : super('Original unavailable over USB.');
  final Object? cause;
  @override
  String toString() =>
      '${super.toString()}${cause == null ? '' : ' Cause: $cause'}';
}

/// Streams one item to a private temporary directory, never into a byte array.
class ViewerStage {
  ViewerStage(
    this.provider,
    this.device,
    this.item, {
    this.maxBytes = 512 * 1024 * 1024,
  });
  final UsbMediaProvider provider;
  final UsbDevice device;
  final UsbMedia item;
  final int maxBytes;
  StreamIterator<List<int>>? _iterator;
  Future<void>? _readerCancellation;
  Future<void> _cancelReader() => _readerCancellation ??=
      _iterator?.cancel().catchError((Object _) {}) ?? Future<void>.value();
  Directory? _directory;
  bool _cancelled = false;
  Future<File>? _operation;
  RandomAccessFile? _ownerLock;

  Future<File> start({void Function(int bytes)? onProgress}) =>
      _operation ??= _copy(onProgress);

  Future<File> _copy(void Function(int)? onProgress) async {
    if (item.size != null && item.size! > maxBytes) {
      throw const FileSystemException(
        'This file exceeds the viewer temporary storage limit.',
      );
    }
    final base = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}elio_viewer_staging_v1',
    );
    if (_cancelled) throw const FileSystemException('Viewing cancelled.');
    await base.create(recursive: true);
    try {
      await cleanupStaleViewerStages(base);
    } on FileSystemException {
      // Failure to inspect old stages must not prevent viewing a new file.
    }
    _directory = await base.createTemp('viewer_');
    final extension =
        RegExp(r'\.[a-zA-Z0-9]{1,8}$').firstMatch(item.name)?.group(0) ?? '';
    final file = File(
      '${_directory!.path}${Platform.pathSeparator}media$extension',
    );
    RandomAccessFile? output;
    try {
      _ownerLock = await markViewerStage(_directory!);
      if (_cancelled) throw const FileSystemException('Viewing cancelled.');
      output = await file.open(mode: FileMode.write);
      final iterator = _iterator = StreamIterator(
        provider.original(device, item),
      );
      var total = 0;
      Future<bool> nextSourceChunk() async {
        try {
          return await iterator.moveNext();
        } catch (error) {
          if (_cancelled) rethrow;
          throw UsbOriginalUnavailable(error);
        }
      }

      while (await nextSourceChunk()) {
        if (_cancelled) throw const FileSystemException('Viewing cancelled.');
        final chunk = iterator.current;
        total += chunk.length;
        if (total > maxBytes) {
          throw const FileSystemException(
            'This file exceeds the viewer temporary storage limit.',
          );
        }
        await output.writeFrom(chunk);
        onProgress?.call(total);
      }
      if (_cancelled) throw const FileSystemException('Viewing cancelled.');
      if (item.size != null && total != item.size) {
        throw const UsbOriginalUnavailable();
      }
      await output.close();
      output = null;
      return file;
    } catch (_) {
      await output?.close();
      await _removeDirectory();
      rethrow;
    } finally {
      await _cancelReader();
      _iterator = null;
    }
  }

  Future<void> _removeDirectory() async {
    final dir = _directory;
    _directory = null;
    await _ownerLock?.close();
    _ownerLock = null;
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // Windows may still have the image open; stale-stage cleanup retries.
      }
    }
  }

  Future<void> dispose() async {
    _cancelled = true;
    if (_iterator != null) await _cancelReader();
    try {
      await _operation;
    } catch (_) {
      /* The viewer reports copy failures. */
    }
    await _removeDirectory();
  }
}
