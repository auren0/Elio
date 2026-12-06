import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_receiver.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:elio/core/transfers/receive_file.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> fixture(String name) =>
    File('test/fixtures/tls/$name').readAsBytes();
Future<String> fingerprint(String name) async {
  final pem = utf8.decode(await fixture(name));
  return sha256
      .convert(base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
      .toString();
}

Future<TransferIdentity> identity(String role, String peer) async =>
    TransferIdentity(
      certificate: await fixture('$role.pem'),
      privateKey: await fixture('$role.key'),
      trustedCa: await fixture('ca.pem'),
      peerSha256: await fingerprint('$peer.pem'),
    );

CompanionItem item(
  String hash,
  int size, {
  String? session,
  String? token,
  int? expiry,
  String uri = 'content://media/external/images/media/42',
  int id = 42,
  int androidApi = 30,
}) => CompanionItem(
  sessionId: session ?? newCompanionId(),
  itemId: token ?? newCompanionId(),
  uri: uri,
  volume: 'external',
  mediaId: id,
  generation: 8,
  storeVersion: 'version',
  name: 'selected.jpg',
  mimeType: 'image/jpeg',
  size: size,
  androidApi: androidApi,
  sha256: hash,
  expiresAt:
      expiry ??
      DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
);

void main() {
  test(
    'exact URI binding, expiry, multiple items and no cross-item replay',
    () {
      final hash = sha256.convert([1, 2, 3]).toString();
      final session = newCompanionId();
      final first = item(hash, 3, session: session);
      final second = item(hash, 3, session: session);
      final guard = CompanionReplayGuard();
      guard.consume(first);
      guard.consume(second);
      expect(() => guard.consume(first), throwsFormatException);
      expect(
        () => guard.consume(
          item(hash, 3, session: session, token: second.itemId),
        ),
        throwsFormatException,
      );
      expect(
        () => item(
          hash,
          3,
          uri: 'content://media/external/images/media/43',
        ).validate(),
        throwsFormatException,
      );
      expect(
        () => item(
          hash,
          3,
          id: 43,
        ).validate(),
        throwsFormatException,
      );
      expect(
        () => CompanionItem.fromJson({...first.toJson(), 'version': 99}),
        throwsFormatException,
      );
      expect(
        () => item(
          hash,
          3,
          androidApi: 29,
        ).validate(),
        throwsFormatException,
      );
    },
  );

  group('expiry is counted on monotonic clocks, not wall clocks', () {
    final hash = sha256.convert([1]).toString();

    test('wall-clock expiresAt set back or forward by an hour is not judged', () {
      final wall = DateTime.now().millisecondsSinceEpoch;
      const hour = 3600 * 1000;
      final guard = CompanionReplayGuard();
      // The receiver's clock an hour behind the phone: expiresAt looks like it
      // is an hour in the future. An hour ahead: it looks an hour in the past.
      guard.consume(item(hash, 1, expiry: wall + hour + 600000));
      guard.consume(item(hash, 1, expiry: wall - hour));
      expect(
        () => item(hash, 1, expiry: 0).validate(),
        throwsFormatException,
      );
    });

    test('an item is rejected once its session is older than 10 minutes', () {
      var now = Duration.zero;
      final guard = CompanionReplayGuard(clock: () => now);
      final session = newCompanionId();
      guard.consume(item(hash, 1, session: session));
      now = const Duration(minutes: 9, seconds: 59);
      guard.consume(item(hash, 1, session: session));
      now = const Duration(minutes: 10, seconds: 1);
      expect(
        () => guard.consume(item(hash, 1, session: session)),
        throwsFormatException,
      );
      // A new session starts its own window.
      guard.consume(item(hash, 1));
    });

    test('wall-clock jumps while time passes do not change the verdict', () {
      // The injected clock stands in for the monotonic one: it only advances
      // by real elapsed time, whatever DateTime.now() does.
      var monotonic = Duration.zero;
      final guard = CompanionReplayGuard(clock: () => monotonic);
      final session = newCompanionId();
      final offsets = [3600 * 1000, -3600 * 1000, 0];
      for (var i = 0; i < offsets.length; i++) {
        monotonic += const Duration(minutes: 2);
        final wall = DateTime.now().millisecondsSinceEpoch + offsets[i];
        guard.consume(item(hash, 1, session: session, expiry: wall + 600000));
      }
      monotonic += const Duration(minutes: 9);
      expect(
        () => guard.consume(item(hash, 1, session: session)),
        throwsFormatException,
      );
    });
  });

  late Directory root;
  late Directory destination;
  late TransferIdentity serverIdentity;
  late TransferIdentity clientIdentity;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('elio_companion_');
    destination = await Directory('${root.path}/approved').create();
    serverIdentity = await identity('server', 'client');
    clientIdentity = await identity('client', 'server');
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  group('receiver availability check and cancellation', () {
    Future<ServerSocket> silentServer() async {
      // Accepts TCP and then says nothing: a stuck or wrong service.
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      server.listen(held.add);
      addTearDown(() async {
        for (final socket in held) {
          socket.destroy();
        }
        await server.close();
      });
      return server;
    }

    test('nothing listening: fails fast with ReceiverUnavailable', () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final clock = Stopwatch()..start();
      await expectLater(
        AndroidCompanionTransfer.probe(
          host: '127.0.0.1',
          port: port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
        ),
        throwsA(isA<ReceiverUnavailable>()),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('a silent peer times out instead of hanging', () async {
      final server = await silentServer();
      final clock = Stopwatch()..start();
      await expectLater(
        AndroidCompanionTransfer.probe(
          host: '127.0.0.1',
          port: server.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          timeout: const Duration(milliseconds: 300),
        ),
        throwsA(isA<ReceiverUnavailable>()),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('cancel interrupts the wait for a silent peer', () async {
      final server = await silentServer();
      final cancellation = CompanionCancellation();
      final clock = Stopwatch()..start();
      final result = AndroidCompanionTransfer.probe(
        host: '127.0.0.1',
        port: server.port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        cancellation: cancellation,
        timeout: const Duration(seconds: 20),
      );
      final outcome = expectLater(result, throwsA(isA<TransferCancelled>()));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      cancellation.cancel();
      await outcome;
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('cancel before the check starts never connects', () async {
      final server = await silentServer();
      final cancellation = CompanionCancellation()..cancel();
      await expectLater(
        AndroidCompanionTransfer.probe(
          host: '127.0.0.1',
          port: server.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          cancellation: cancellation,
        ),
        throwsA(isA<TransferCancelled>()),
      );
    });

    test('send cancelled while waiting for the PC stops at once and leaves the file alone', () async {
      final server = await silentServer();
      final source = File('${root.path}/stage.jpg');
      final bytes = List<int>.generate(1000, (n) => n % 251);
      await source.writeAsBytes(bytes);
      final cancellation = CompanionCancellation();
      final clock = Stopwatch()..start();
      final result = AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: server.port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: item(sha256.convert(bytes).toString(), bytes.length),
        stagedOriginal: source,
        cancellation: cancellation,
      );
      final outcome = expectLater(result, throwsA(isA<TransferCancelled>()));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      cancellation.cancel();
      await outcome;
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
      expect(await source.readAsBytes(), bytes);
    });

    test('against a running receiver the check succeeds and is not an error there', () async {
      final listener = await AndroidCompanionTransfer.bind(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: serverIdentity,
      );
      try {
        final received = listener.first.then(
          (socket) => AndroidCompanionTransfer.receive(
            socket: socket,
            identity: serverIdentity,
            destination: destination,
            maxBytes: 1024,
            replayGuard: CompanionReplayGuard(),
            approve: (_) async => true,
          ),
        );
        final outcome = expectLater(
          received,
          throwsA(isA<CompanionConnectionClosedEarly>()),
        );
        await AndroidCompanionTransfer.probe(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
        );
        await outcome;
      } finally {
        await listener.close();
      }
    });
  });

  test('paired selected original is independently verified at approved destination', () async {
    final source = File('${root.path}/stage.jpg');
    final bytes = List<int>.generate(100001, (n) => n % 251);
    await source.writeAsBytes(bytes);
    final selected = item(sha256.convert(bytes).toString(), bytes.length);
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final received = listener.first.then(
        (socket) => AndroidCompanionTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1024 * 1024,
          replayGuard: CompanionReplayGuard(),
          approve: (offer) async =>
              offer.uri == selected.uri && offer.itemId == selected.itemId,
        ),
      );
      await AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: listener.port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: selected,
        stagedOriginal: source,
      );
      final receipt = await received;
      expect(receipt.item.uri, selected.uri);
      expect(await receipt.file.readAsBytes(), bytes);
      expect(await source.readAsBytes(), bytes);
    } finally {
      await listener.close();
    }
  });

  test('unavailable receiver fails without publishing anything', () async {
    final bytes = [1, 2, 3];
    final source = File('${root.path}/stage.jpg')..writeAsBytesSync(bytes);
    final selected = item(sha256.convert(bytes).toString(), 3);
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    await expectLater(
      AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: selected,
        stagedOriginal: source,
      ),
      throwsA(isA<SocketException>()),
    );
    expect(await destination.list().toList(), isEmpty);
    expect(await source.readAsBytes(), bytes);
  });

  test('user denial preserves both source and destination', () async {
    final source = File('${root.path}/stage.jpg')..writeAsBytesSync([1, 2, 3]);
    final selected = item(sha256.convert([1, 2, 3]).toString(), 3);
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final received = listener.first.then(
        (socket) => AndroidCompanionTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 100,
          replayGuard: CompanionReplayGuard(),
          approve: (_) async => false,
        ),
      );
      final denied = expectLater(received, throwsA(isA<TransferRejected>()));
      await expectLater(
        AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          item: selected,
          stagedOriginal: source,
        ),
        throwsA(isA<TransferRejected>()),
      );
      await denied;
      expect(await destination.list().toList(), isEmpty);
      expect(await source.readAsBytes(), [1, 2, 3]);
    } finally {
      await listener.close();
    }
  });

  test('approval of one session item does not authorize another', () async {
    final bytes = [1, 2, 3];
    final source = File('${root.path}/stage.jpg')..writeAsBytesSync(bytes);
    final session = newCompanionId();
    final first = item(sha256.convert(bytes).toString(), 3, session: session);
    final second = item(sha256.convert(bytes).toString(), 3, session: session);
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    final results = <Future<CompanionReceipt>>[];
    final guard = CompanionReplayGuard();
    final subscription = listener.listen((socket) {
      final result = AndroidCompanionTransfer.receive(
        socket: socket,
        identity: serverIdentity,
        destination: destination,
        maxBytes: 100,
        replayGuard: guard,
        approve: (offered) async => offered.itemId == first.itemId,
      );
      results.add(result);
      unawaited(result.then((_) {}, onError: (Object _) {}));
    });
    try {
      await AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: listener.port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: first,
        stagedOriginal: source,
      );
      expect((await results[0]).item.itemId, first.itemId);
      await expectLater(
        AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          item: second,
          stagedOriginal: source,
        ),
        throwsA(isA<TransferRejected>()),
      );
      await expectLater(results[1], throwsA(isA<TransferRejected>()));
      expect(await destination.list().length, 1);
    } finally {
      await subscription.cancel();
      await listener.close();
    }
  });

  test('changed staged bytes fail before network access', () async {
    final source = File('${root.path}/stage.jpg')..writeAsBytesSync([4, 5, 6]);
    final selected = item(sha256.convert([1, 2, 3]).toString(), 3);
    await expectLater(
      AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: 1,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: selected,
        stagedOriginal: source,
      ),
      throwsFormatException,
    );
    expect(await destination.list().toList(), isEmpty);
  });

  test('unpaired certificate cannot access receiver', () async {
    final wrongPin = await identity('server', 'server');
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: wrongPin,
    );
    try {
      final result = listener.first.then(
        (socket) => AndroidCompanionTransfer.receive(
          socket: socket,
          identity: wrongPin,
          destination: destination,
          maxBytes: 100,
          replayGuard: CompanionReplayGuard(),
          approve: (_) async => true,
        ),
      );
      final failed = expectLater(result, throwsA(isA<HandshakeException>()));
      final socket = await SecureSocket.connect(
        '127.0.0.1',
        listener.port,
        context: clientIdentity.context,
      );
      await failed;
      socket.destroy();
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test('disconnect during body never publishes incomplete file', () async {
    final selected = item(sha256.convert(List.filled(100, 7)).toString(), 100);
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final result = listener.first.then(
        (socket) => AndroidCompanionTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1000,
          replayGuard: CompanionReplayGuard(),
          approve: (_) async => true,
        ),
      );
      final raw = await Socket.connect('127.0.0.1', listener.port);
      final socket = await SecureSocket.secure(
        raw,
        host: 'localhost',
        context: clientIdentity.context,
      );
      final iterator = StreamIterator<Uint8List>(socket);
      expect(await iterator.moveNext(), true);
      final challenge = iterator.current;
      final header = utf8.encode(
        jsonEncode({
          ...selected.toJson(),
          'challenge': base64.encode(challenge),
        }),
      );
      socket.add(
        (ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
      );
      socket.add(header);
      await socket.flush();
      expect(await iterator.moveNext(), true);
      expect(iterator.current[0], 2);
      socket.add(List.filled(10, 7));
      await socket.flush();
      socket.destroy();
      await expectLater(result, throwsA(anything));
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test('verification failure never publishes a file', () async {
    final selected = item(sha256.convert(List.filled(100, 7)).toString(), 100);
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final received = listener.first.then(
        (socket) => AndroidCompanionTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1000,
          replayGuard: CompanionReplayGuard(),
          approve: (_) async => true,
        ),
      );
      final failure = expectLater(received, throwsFormatException);
      final raw = await Socket.connect('127.0.0.1', listener.port);
      final socket = await SecureSocket.secure(
        raw,
        host: 'localhost',
        context: clientIdentity.context,
      );
      final iterator = StreamIterator<Uint8List>(socket);
      expect(await iterator.moveNext(), true);
      final header = utf8.encode(
        jsonEncode({
          ...selected.toJson(),
          'challenge': base64.encode(iterator.current),
        }),
      );
      socket.add(
        (ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
      );
      socket.add(header);
      await socket.flush();
      expect(await iterator.moveNext(), true);
      expect(iterator.current[0], 2);
      socket.add(List.filled(100, 8));
      await socket.flush();
      await failure;
      socket.destroy();
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test('receiver cancellation discards partial data', () async {
    final selected = item(sha256.convert(List.filled(100, 7)).toString(), 100);
    final cancel = CompanionCancellation();
    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    try {
      final received = listener.first.then(
        (socket) => AndroidCompanionTransfer.receive(
          socket: socket,
          identity: serverIdentity,
          destination: destination,
          maxBytes: 1000,
          replayGuard: CompanionReplayGuard(),
          approve: (_) async => true,
          cancellation: cancel,
        ),
      );
      final failure = expectLater(received, throwsA(anything));
      final raw = await Socket.connect('127.0.0.1', listener.port);
      final socket = await SecureSocket.secure(
        raw,
        host: 'localhost',
        context: clientIdentity.context,
      );
      final iterator = StreamIterator<Uint8List>(socket);
      expect(await iterator.moveNext(), true);
      final header = utf8.encode(
        jsonEncode({
          ...selected.toJson(),
          'challenge': base64.encode(iterator.current),
        }),
      );
      socket.add(
        (ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
      );
      socket.add(header);
      await socket.flush();
      expect(await iterator.moveNext(), true);
      expect(iterator.current[0], 2);
      socket.add(List.filled(10, 7));
      await socket.flush();
      cancel.cancel();
      await failure;
      socket.destroy();
      expect(await destination.list().toList(), isEmpty);
    } finally {
      await listener.close();
    }
  });

  test('cleanStaleCompanionStaging removes abandoned temp directories', () async {
    final destination = await Directory.systemTemp.createTemp('elio_stale_staging_');
    try {
      final stale1 = await Directory('${destination.path}/.elio-companion-abc123').create();
      await File('${stale1.path}/partial.tmp').writeAsString('abandoned');
      final stale2 = await Directory('${destination.path}/.elio-companion-xyz789').create();
      final legitimate = File('${destination.path}/keep_photo.jpg');
      await legitimate.writeAsString('keep');

      AndroidCompanionTransfer.cleanStaleCompanionStaging(destination);

      expect(await stale1.exists(), isFalse);
      expect(await stale2.exists(), isFalse);
      expect(await legitimate.exists(), isTrue);
    } finally {
      if (await destination.exists()) await destination.delete(recursive: true);
    }
  });

  test('multiple transfers of identical filename safely avoid collision and overwrite', () async {
    final source = File('${root.path}/stage_collision.jpg');
    final bytes = [10, 20, 30, 40, 50];
    await source.writeAsBytes(bytes);
    final hash = sha256.convert(bytes).toString();

    final item1 = item(hash, bytes.length, id: 101, uri: 'content://media/external/images/media/101');
    final item2 = item(hash, bytes.length, id: 102, uri: 'content://media/external/images/media/102');

    final listener = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: serverIdentity,
    );
    final sockets = StreamIterator(listener);
    try {
      // First transfer
      final nextSocket1 = sockets.moveNext();
      final sendFuture1 = AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: listener.port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: item1,
        stagedOriginal: source,
      );
      await nextSocket1;
      final receipt1 = await AndroidCompanionTransfer.receive(
        socket: sockets.current,
        identity: serverIdentity,
        destination: destination,
        maxBytes: 1024 * 1024,
        replayGuard: CompanionReplayGuard(),
        approve: (_) async => true,
      );
      await sendFuture1;

      // Second transfer with same file and destination
      final nextSocket2 = sockets.moveNext();
      final sendFuture2 = AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: listener.port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: item2,
        stagedOriginal: source,
      );
      await nextSocket2;
      final receipt2 = await AndroidCompanionTransfer.receive(
        socket: sockets.current,
        identity: serverIdentity,
        destination: destination,
        maxBytes: 1024 * 1024,
        replayGuard: CompanionReplayGuard(),
        approve: (_) async => true,
      );
      await sendFuture2;

      expect(receipt1.file.path, isNot(receipt2.file.path));
      expect(await receipt1.file.exists(), isTrue);
      expect(await receipt2.file.exists(), isTrue);
      expect(await receipt1.file.readAsBytes(), bytes);
      expect(await receipt2.file.readAsBytes(), bytes);
    } finally {
      await sockets.cancel();
      await listener.close();
    }
  });

  group('real receiver: availability check followed by transfers', () {
    Future<
      ({
        CompanionReceiverController receiver,
        List<Object> errors,
        List<CompanionReceipt> receipts,
      })
    >
    startReceiver() async {
      final errors = <Object>[];
      final receipts = <CompanionReceipt>[];
      final receiver = CompanionReceiverController(
        identityProvider: () async => serverIdentity,
        approve: (_) async => true,
        replayGuard: CompanionReplayGuard(),
        onTransferError: errors.add,
        onReceipt: receipts.add,
      );
      expect(
        await receiver.start(
          bindAddress: InternetAddress.loopbackIPv4,
          port: 0,
          destination: destination,
        ),
        isTrue,
      );
      addTearDown(() async {
        await receiver.stop();
        receiver.dispose();
      });
      return (receiver: receiver, errors: errors, receipts: receipts);
    }

    Future<void> sendOne(int port, int index, {required bool probeFirst}) async {
      final source = File('${root.path}/stage_$index.jpg');
      final bytes = List<int>.generate(2000 + index, (n) => (n + index) % 251);
      await source.writeAsBytes(bytes);
      if (probeFirst) {
        await AndroidCompanionTransfer.probe(
          host: '127.0.0.1',
          port: port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
        );
      }
      await AndroidCompanionTransfer.send(
        host: '127.0.0.1',
        port: port,
        identity: clientIdentity,
        tlsServerName: 'localhost',
        item: item(sha256.convert(bytes).toString(), bytes.length),
        stagedOriginal: source,
      );
    }

    test('check then transfer, repeated, never sees a dropped connection', () async {
      final r = await startReceiver();
      for (var i = 0; i < 20; i++) {
        await sendOne(r.receiver.port!, i, probeFirst: true);
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.errors, isEmpty);
      expect(r.receipts, hasLength(20));
    });

    test('a transfer that arrives while the previous connection is still closing is not dropped', () async {
      final r = await startReceiver();
      // Stands in for the availability check / previous file: connects, takes
      // the challenge and lingers before hanging up.
      final holder = await SecureSocket.secure(
        await Socket.connect('127.0.0.1', r.receiver.port!),
        host: 'localhost',
        context: clientIdentity.context,
      );
      final held = StreamIterator(holder);
      await held.moveNext();
      Timer(const Duration(milliseconds: 600), holder.destroy);
      await sendOne(r.receiver.port!, 1, probeFirst: false);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.errors, isEmpty);
      expect(r.receipts, hasLength(1));
    });

    test('receiver hanging up mid-protocol: error names the stage, nothing is published, original stays', () async {
      final listener = await AndroidCompanionTransfer.bind(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: serverIdentity,
      );
      addTearDown(listener.close);
      listener.listen((socket) async {
        socket.add(List<int>.filled(32, 7));
        await socket.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        socket.destroy(); // closes before approving
      });
      final source = File('${root.path}/stage.jpg');
      final bytes = List<int>.generate(3000, (n) => n % 251);
      await source.writeAsBytes(bytes);
      await expectLater(
        AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          item: item(sha256.convert(bytes).toString(), bytes.length),
          stagedOriginal: source,
        ),
        throwsA(
          isA<CompanionPeerClosed>().having((e) => e.stage, 'stage', 'approval'),
        ),
      );
      expect(await source.readAsBytes(), bytes);
      expect(destination.listSync(), isEmpty);
    });

    test('items whose wall-clock expiry looks an hour off still transfer (clock set back/forward)', () async {
      final r = await startReceiver();
      final wall = DateTime.now().millisecondsSinceEpoch;
      for (final (i, expiry) in [
        wall + 3600 * 1000 + 600000, // receiver clock an hour behind
        wall - 3600 * 1000, // receiver clock an hour ahead
      ].indexed) {
        final source = File('${root.path}/jump_$i.jpg');
        final bytes = List<int>.generate(3000 + i, (n) => (n * 7 + i) % 251);
        await source.writeAsBytes(bytes);
        await AndroidCompanionTransfer.probe(
          host: '127.0.0.1',
          port: r.receiver.port!,
          identity: clientIdentity,
          tlsServerName: 'localhost',
        );
        await AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: r.receiver.port!,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          item: item(
            sha256.convert(bytes).toString(),
            bytes.length,
            expiry: expiry,
          ),
          stagedOriginal: source,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.errors, isEmpty);
      expect(r.receipts, hasLength(2));
    });

    test('back-to-back transfers (a batch) never see a dropped connection', () async {
      final r = await startReceiver();
      for (var i = 0; i < 20; i++) {
        await sendOne(r.receiver.port!, i, probeFirst: false);
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.errors, isEmpty);
      expect(r.receipts, hasLength(20));
    });
  });
}
