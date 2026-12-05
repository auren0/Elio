import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:elio/core/transfers/file_integrity.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:elio/core/transfers/receiving_service.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> fixture(String name) =>
    File('test/fixtures/tls/$name').readAsBytes();
Future<String> fingerprint(String name) async {
  final pem = utf8.decode(await fixture(name));
  final der = base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''));
  return sha256.convert(der).toString();
}

Future<TransferIdentity> identity(String role, String peer) async =>
    TransferIdentity(
      certificate: await fixture('$role.pem'),
      privateKey: await fixture('$role.key'),
      trustedCa: await fixture('ca.pem'),
      peerSha256: await fingerprint('$peer.pem'),
    );

void main() {
  late Directory dir;
  late TransferIdentity serverIdentity;
  late TransferIdentity clientIdentity;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('elio_network_');
    serverIdentity = await identity('server', 'client');
    clientIdentity = await identity('client', 'server');
  });
  tearDown(() async => dir.delete(recursive: true));

  test('TLS endpoints transfer a real file and verify its SHA-256', () async {
    final source = File('${dir.path}/source.jpg');
    final data = List<int>.generate(256 * 1024 + 31, (i) => i % 251);
    await source.writeAsBytes(data);
    final destination = await Directory('${dir.path}/received').create();
    final listener = await NetworkTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final received = listener.first.then(
        (socket) => NetworkTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1024 * 1024,
          onOffer: (_) async => true,
        ),
      );
      await NetworkTransfer.send(
        host: '127.0.0.1',
        port: listener.port,
        identity: clientIdentity,
        file: source,
        name: 'photo.jpg',
      );
      final output = await received;
      expect(await sha256File(output), await sha256File(source));
      expect(await output.readAsBytes(), data);
    } finally {
      await listener.close();
    }
  });

  test('transfers to a separate receiver process', () async {
    final source = File('${dir.path}/source.jpg');
    final data = List<int>.generate(150000, (i) => i % 239);
    await source.writeAsBytes(data);
    final destination = await Directory('${dir.path}/received').create();
    final process = await Process.start('dart', [
      'run',
      'test/support/receive_process.dart',
      destination.path,
    ], runInShell: Platform.isWindows);
    final lines = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    final errors = process.stderr.transform(utf8.decoder).join();
    try {
      expect(
        await lines.moveNext().timeout(const Duration(seconds: 30)),
        isTrue,
      );
      final port = int.parse(lines.current);
      await NetworkTransfer.send(
        host: '127.0.0.1',
        port: port,
        identity: clientIdentity,
        file: source,
        name: 'photo.jpg',
      );
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 30),
      );
      expect(exitCode, 0, reason: await errors);
      final received = File('${destination.path}/photo.jpg');
      expect(await sha256File(received), await sha256File(source));
      expect(await received.readAsBytes(), data);
    } finally {
      process.kill();
      await lines.cancel();
    }
  });

  test('rejects a peer with a mismatched certificate pin', () async {
    final listener = await NetworkTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final source = File('${dir.path}/source.jpg');
      await source.writeAsString('not sent');
      final wrongPin = await identity('client', 'client');
      final incoming = listener.first;
      await expectLater(
        NetworkTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: wrongPin,
          file: source,
          name: 'photo.jpg',
        ),
        throwsA(isA<HandshakeException>()),
      );
      (await incoming).destroy();
      expect(await dir.list().length, 1);
    } finally {
      await listener.close();
    }
  });

  test('receiver rejects an unpinned client before writing', () async {
    final wrongServerPin = await identity('server', 'server');
    final listener = await NetworkTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: wrongServerPin,
    );
    try {
      final received = listener.first.then(
        (socket) => NetworkTransfer.receive(
          socket: socket,
          identity: wrongServerPin,
          destination: dir,
          maxBytes: 1024,
          onOffer: (_) async => true,
        ),
      );
      final failure = expectLater(received, throwsA(isA<HandshakeException>()));
      final socket = await SecureSocket.connect(
        '127.0.0.1',
        listener.port,
        context: clientIdentity.context,
      );
      await failure;
      socket.destroy();
      expect(await dir.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test('receiver rejects a file larger than its configured limit', () async {
    final source = File('${dir.path}/source.jpg');
    await source.writeAsBytes([1, 2, 3]);
    final destination = await Directory('${dir.path}/received').create();
    final listener = await NetworkTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final received = listener.first.then(
        (socket) => NetworkTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 2,
          onOffer: (_) async => true,
        ),
      );
      final failure = expectLater(received, throwsFormatException);
      await expectLater(
        NetworkTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          file: source,
          name: 'photo.jpg',
        ),
        throwsA(anything),
      );
      await failure;
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test('requires explicit approval before receiving file data', () async {
    final source = File('${dir.path}/source.jpg');
    await source.writeAsBytes(List.filled(128 * 1024, 7));
    final destination = await Directory('${dir.path}/received').create();
    final listener = await NetworkTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    final offered = Completer<void>();
    final decision = Completer<bool>();
    try {
      final received = listener.first.then(
        (socket) => NetworkTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1024 * 1024,
          onOffer: (file) {
            offered.complete();
            return decision.future;
          },
        ),
      );
      final receiveFailure = expectLater(
        received,
        throwsA(isA<TransferRejected>()),
      );
      var sent = 0;
      final sending = NetworkTransfer.send(
        host: '127.0.0.1',
        port: listener.port,
        identity: clientIdentity,
        file: source,
        name: 'photo.jpg',
        onProgress: (bytes, _) => sent = bytes,
      );
      final sendFailure = expectLater(
        sending,
        throwsA(isA<TransferRejected>()),
      );
      await offered.future.timeout(const Duration(seconds: 10));
      expect(await destination.list().toList(), isEmpty);
      expect(sent, 0);
      decision.complete(false);
      await receiveFailure;
      await sendFailure;
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test(
    'receiving service approves and stores an actual TLS transfer',
    () async {
      final source = File('${dir.path}/source.jpg');
      await source.writeAsBytes(List<int>.generate(100000, (i) => i % 251));
      final destination = await Directory('${dir.path}/received').create();
      final completed = Completer<File>();
      final progress = <int>[];
      final errors = <Object>[];
      final service = await ReceivingService.start(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: serverIdentity,
        destination: destination,
        maxBytes: 200000,
        onOffer: (metadata) async => metadata.name == 'photo.jpg',
        onProgress: (received, _) => progress.add(received),
        onComplete: completed.complete,
        onError: (error, _) => errors.add(error),
      );
      try {
        await NetworkTransfer.send(
          host: '127.0.0.1',
          port: service.port,
          identity: clientIdentity,
          file: source,
          name: 'photo.jpg',
        );
        final received = await completed.future.timeout(
          const Duration(seconds: 10),
        );
        expect(await sha256File(received), await sha256File(source));
        expect(progress.last, 100000);
        expect(errors, isEmpty);
      } finally {
        await service.stop();
      }
    },
  );

  test('stopping receiving service cancels a pending approval', () async {
    final source = File('${dir.path}/source.jpg');
    await source.writeAsString('content');
    final destination = await Directory('${dir.path}/received').create();
    final offered = Completer<void>();
    final decision = Completer<bool>();
    final service = await ReceivingService.start(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
      destination: destination,
      maxBytes: 100,
      onOffer: (_) {
        offered.complete();
        return decision.future;
      },
      onError: (_, _) {},
    );
    final sending = NetworkTransfer.send(
      host: '127.0.0.1',
      port: service.port,
      identity: clientIdentity,
      file: source,
      name: 'photo.jpg',
    );
    final failed = expectLater(sending, throwsA(anything));
    await offered.future.timeout(const Duration(seconds: 10));
    await service.stop().timeout(const Duration(seconds: 10));
    await failed;
    expect(await destination.list().toList(), isEmpty);
  });

  test('cancelling a transfer removes a partial received file', () async {
    final source = File('${dir.path}/source.jpg');
    await source.writeAsBytes(List<int>.filled(512 * 1024, 12));
    final destination = await Directory('${dir.path}/received').create();
    final listener = await NetworkTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    final cancellation = NetworkCancellation();
    try {
      final received = listener.first.then(
        (socket) => NetworkTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1024 * 1024,
          onOffer: (_) async => true,
        ),
      );
      final failure = expectLater(received, throwsA(anything));
      await expectLater(
        NetworkTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          file: source,
          name: 'photo.jpg',
          cancellation: cancellation,
          onProgress: (sent, total) {
            if (sent < total) cancellation.cancel();
          },
        ),
        throwsA(anything),
      );
      await failure;
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  for (final interrupted in [false, true]) {
    test(
      interrupted
          ? 'interrupted TLS stream removes partial file'
          : 'rejects invalid protocol data',
      () async {
        final listener = await NetworkTransfer.bind(
          address: InternetAddress.loopbackIPv4,
          port: 0,
          identity: serverIdentity,
        );
        try {
          final partialWritten = Completer<void>();
          final received = listener.first.then(
            (socket) => NetworkTransfer.receive(
              socket: socket,
              identity: serverIdentity,
              destination: dir,
              maxBytes: 1024,
              onOffer: (_) async => true,
              onProgress: (_, _) {
                if (!partialWritten.isCompleted) partialWritten.complete();
              },
            ),
          );
          final failure = expectLater(received, throwsA(anything));
          final socket = await SecureSocket.connect(
            '127.0.0.1',
            listener.port,
            context: clientIdentity.context,
          );
          clientIdentity.verify(socket);
          if (interrupted) {
            final header = utf8.encode(
              jsonEncode({
                'version': 2,
                'name': 'partial.jpg',
                'size': 12,
                'sha256': sha256
                    .convert(utf8.encode('hello world!'))
                    .toString(),
              }),
            );
            final length = ByteData(4)..setUint32(0, header.length);
            socket.add(length.buffer.asUint8List());
            socket.add(header);
            await socket.flush();
            final responses = StreamIterator(socket);
            expect(
              await responses.moveNext().timeout(const Duration(seconds: 10)),
              isTrue,
            );
            expect(responses.current, [2]);
            socket.add(utf8.encode('hello'));
            await socket.flush();
            await partialWritten.future.timeout(const Duration(seconds: 10));
          } else {
            socket.add([0, 1, 0, 0]);
          }
          await socket.flush();
          await socket.close();
          await failure;
          expect(await dir.list().toList(), isEmpty);
        } finally {
          await listener.close();
        }
      },
    );
  }
}
