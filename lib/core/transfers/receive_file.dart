import 'dart:io';

import 'package:crypto/crypto.dart';

import 'transfer_file.dart';

class TransferCancelled implements Exception {}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Saves an already approved byte stream, never replacing an existing file.
/// The caller must authenticate the peer and obtain consent before invoking it.
Future<File> receiveFile({
  required Directory directory,
  required TransferFile metadata,
  required Stream<List<int>> bytes,
  bool Function()? isCancelled,
  void Function(int received, int total)? onProgress,
}) async {
  if (!await directory.exists()) {
    throw FileSystemException(
      'Destination directory does not exist',
      directory.path,
    );
  }
  File? target;
  for (var suffix = 0; suffix < 10000; suffix++) {
    final dot = metadata.name.lastIndexOf('.');
    final stem = dot > 0 ? metadata.name.substring(0, dot) : metadata.name;
    final ext = dot > 0 ? metadata.name.substring(dot) : '';
    final name = suffix == 0 ? metadata.name : '$stem ($suffix)$ext';
    final candidate = File('${directory.path}${Platform.pathSeparator}$name');
    try {
      await candidate.create(exclusive: true);
      target = candidate;
      break;
    } on FileSystemException {
      if (!await candidate.exists()) rethrow;
    }
  }
  if (target == null) throw const FileSystemException('No available file name');
  RandomAccessFile? output;
  var success = false;
  final digest = _DigestSink();
  final hash = sha256.startChunkedConversion(digest);
  var count = 0;
  try {
    output = await target.open(mode: FileMode.write);
    await for (final chunk in bytes) {
      if (isCancelled?.call() ?? false) throw TransferCancelled();
      if (chunk.length > metadata.size - count) {
        throw const FormatException('Received more data than declared');
      }
      await output.writeFrom(chunk);
      hash.add(chunk);
      count += chunk.length;
      onProgress?.call(count, metadata.size);
    }
    if (isCancelled?.call() ?? false) throw TransferCancelled();
    if (count != metadata.size) {
      throw const FormatException('Transfer interrupted');
    }
    hash.close();
    if (digest.value.toString() != metadata.sha256) {
      throw const FormatException('File integrity check failed');
    }
    await output.flush();
    await output.close();
    output = null;
    success = true;
    return target;
  } finally {
    try {
      await output?.close();
    } finally {
      if (!success && await target.exists()) await target.delete();
    }
  }
}
