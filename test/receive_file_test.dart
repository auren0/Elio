import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:elio/core/transfers/receive_file.dart';
import 'package:elio/core/transfers/transfer_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(
    () async => dir = await Directory.systemTemp.createTemp('elio_receive_'),
  );
  tearDown(() async => dir.delete(recursive: true));
  TransferFile info(String name, List<int> data) => TransferFile(
    name: name,
    size: data.length,
    sha256: sha256.convert(data).toString(),
  );

  test('streams, verifies, and avoids overwriting existing files', () async {
    final original = File('${dir.path}/photo.jpg');
    await original.writeAsString('existing');
    final data = utf8.encode('new image');
    final progress = <int>[];
    final result = await receiveFile(
      directory: dir,
      metadata: info('photo.jpg', data),
      bytes: Stream.fromIterable([data.sublist(0, 3), data.sublist(3)]),
      onProgress: (received, _) => progress.add(received),
    );
    expect(await original.readAsString(), 'existing');
    expect(await result.readAsBytes(), data);
    expect(result.path, endsWith('photo (1).jpg'));
    expect(progress, [3, data.length]);
  });
  test('removes incomplete, corrupted, and cancelled files', () async {
    final data = utf8.encode('abc');
    final metadata = info('image.jpg', data);
    for (final stream in [
      Stream.value(data.sublist(0, 1)),
      Stream.value(utf8.encode('xyz')),
      Stream.value(utf8.encode('abcd')),
    ]) {
      await expectLater(
        receiveFile(directory: dir, metadata: metadata, bytes: stream),
        throwsFormatException,
      );
      expect(await dir.list().toList(), isEmpty);
    }
    await expectLater(
      receiveFile(
        directory: dir,
        metadata: metadata,
        bytes: Stream.value(data),
        isCancelled: () => true,
      ),
      throwsA(isA<TransferCancelled>()),
    );
    expect(await dir.list().toList(), isEmpty);
  });
  test('handles empty files', () async {
    final result = await receiveFile(
      directory: dir,
      metadata: info('empty.jpg', []),
      bytes: const Stream.empty(),
    );
    expect(await result.length(), 0);
  });
}
