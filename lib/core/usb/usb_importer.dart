import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../transfers/file_integrity.dart';
import '../transfers/transfer_file.dart';
import 'commit_copy.dart';
import 'usb_media_provider.dart';

class UsbImportCancelled implements Exception {}

class UsbImportCancellation {
  bool _cancelled = false;
  void Function()? _interrupt;
  bool get cancelled => _cancelled;
  void cancel() {
    if (!cancelled) {
      _cancelled = true;
      _interrupt?.call();
    }
  }

  void check() {
    if (cancelled) throw UsbImportCancelled();
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

class UsbCopyResult {
  const UsbCopyResult(
    this.file, {
    required this.sourceVerified,
    required this.sha256,
  });
  final File file;
  final bool sourceVerified;
  final String sha256;
}

class UsbImporter {
  UsbImporter(this.provider);
  final UsbMediaProvider provider;

  Future<List<File>> import({
    required UsbDevice device,
    required List<UsbMedia> items,
    required Directory destination,
    required UsbImportCancellation cancellation,
    void Function(int completed, int total, int filesCompleted, int filesTotal)?
    onProgress,
  }) async {
    if (!await destination.exists()) {
      throw FileSystemException('Destination does not exist', destination.path);
    }
    for (final item in items) {
      if (item.size == null || item.size! < 0) {
        throw FormatException(
          'The phone did not report the size of ${item.name}; the transferred file cannot be verified.',
        );
      }
      TransferFile(name: item.name, size: item.size!, sha256: '0' * 64);
    }
    final total = items.fold<int>(0, (sum, item) => sum + item.size!);
    final results = <File>[];
    var done = 0;
    for (final item in items) {
      final result = await copyOne(
        device: device,
        item: item,
        destination: destination,
        cancellation: cancellation,
        onProgress: (bytes) =>
            onProgress?.call(done + bytes, total, results.length, items.length),
      );
      results.add(result.file);
      done += item.size!;
      onProgress?.call(done, total, results.length, items.length);
    }
    return results;
  }

  Future<UsbCopyResult> copyOne({
    required UsbDevice device,
    required UsbMedia item,
    required Directory destination,
    required UsbImportCancellation cancellation,
    void Function(int bytes)? onProgress,
  }) async {
    cancellation.check();
    if (!await destination.exists()) {
      throw FileSystemException('Destination does not exist', destination.path);
    }
    if (item.size == null || item.size! < 0) {
      throw const FormatException('The phone did not report the file size.');
    }
    TransferFile(name: item.name, size: item.size!, sha256: '0' * 64);
    final staging = await destination.createTemp('.elio-copy-');
    final file = File('${staging.path}${Platform.pathSeparator}partial');
    var completed = false;
    RandomAccessFile? output;
    final digest = _DigestSink();
    final hashing = sha256.startChunkedConversion(digest);
    StreamIterator<List<int>>? reader;
    Future<void>? readerCancellation;
    void Function()? interrupt;
    try {
      if (cancellation._interrupt != null) {
        throw StateError('Cancellation token is already in use');
      }
      reader = StreamIterator<List<int>>(provider.original(device, item));
      final activeReader = reader;
      interrupt = () {
        readerCancellation ??= activeReader.cancel().catchError((Object _) {});
        unawaited(readerCancellation);
      };
      cancellation._interrupt = interrupt;
      cancellation.check();
      output = await file.open(mode: FileMode.write);
      var written = 0;
      while (await reader.moveNext()) {
        cancellation.check();
        final bytes = reader.current;
        written += bytes.length;
        if (written > item.size!) {
          throw const FormatException(
            'The phone sent more data than expected.',
          );
        }
        await output.writeFrom(bytes);
        hashing.add(bytes);
        onProgress?.call(written);
      }
      cancellation.check();
      if (written != item.size) {
        throw const FormatException('The phone sent an incomplete file.');
      }
      hashing.close();
      await output.flush();
      await output.close();
      output = null;
      final actual = await sha256File(file, checkCancelled: cancellation.check);
      if (actual != digest.value.toString()) {
        throw const FormatException(
          'The saved file failed SHA-256 verification.',
        );
      }
      // A second WPD read is independent of the transfer stream. Failure to
      // re-read is reported as completion-only, never as source verification.
      String? sourceHash;
      try {
        sourceHash = await _sourceDigest(device, item, cancellation);
      } on UsbImportCancelled {
        rethrow;
      } catch (_) {
        cancellation.check();
      }
      if (sourceHash != null && sourceHash != actual) {
        throw const FormatException('Source verification failed.');
      }
      cancellation.check();
      if (item.modified != null) await file.setLastModified(item.modified!);
      cancellation.check();
      final finalFile = await _publish(file, destination, item.name);
      completed = true;
      return UsbCopyResult(
        finalFile,
        sourceVerified: sourceHash != null,
        sha256: actual,
      );
    } catch (_) {
      // Cancellation wins over a racing disconnect/read error. Never turn an
      // interrupted transfer into completion-only or an ordinary batch failure.
      cancellation.check();
      rethrow;
    } finally {
      if (identical(cancellation._interrupt, interrupt)) {
        cancellation._interrupt = null;
      }
      await (readerCancellation ?? reader?.cancel());
      await output?.close();
      if (!completed && await file.exists()) await file.delete();
      if (await staging.exists()) await staging.delete();
    }
  }

  Future<String> _sourceDigest(
    UsbDevice device,
    UsbMedia item,
    UsbImportCancellation cancellation,
  ) async {
    final sink = _DigestSink();
    final hash = sha256.startChunkedConversion(sink);
    final reader = StreamIterator<List<int>>(provider.original(device, item));
    Future<void>? readerCancellation;
    void interrupt() {
      readerCancellation ??= reader.cancel().catchError((Object _) {});
      unawaited(readerCancellation);
    }

    cancellation._interrupt = interrupt;
    var count = 0;
    try {
      cancellation.check();
      while (await reader.moveNext()) {
        cancellation.check();
        count += reader.current.length;
        if (count > item.size!) throw const FormatException('Source changed.');
        hash.add(reader.current);
      }
      cancellation.check();
      if (count != item.size) {
        throw const FormatException('Source read incomplete.');
      }
      hash.close();
      return sink.value.toString();
    } finally {
      if (identical(cancellation._interrupt, interrupt)) {
        cancellation._interrupt = null;
      }
      await (readerCancellation ?? reader.cancel());
    }
  }

  Future<File> _publish(File temporary, Directory dir, String name) async {
    final dot = name.lastIndexOf('.');
    final stem = dot <= 0 ? name : name.substring(0, dot);
    final ext = dot <= 0 ? '' : name.substring(dot);
    for (var suffix = 0; suffix < 10000; suffix++) {
      final candidate = suffix == 0 ? name : '$stem ($suffix)$ext';
      TransferFile(name: candidate, size: 0, sha256: '0' * 64);
      final file = File('${dir.path}${Platform.pathSeparator}$candidate');
      if (await commitCopy(temporary, file)) return file;
    }
    throw FileSystemException('Could not choose an unused file name', name);
  }
}
