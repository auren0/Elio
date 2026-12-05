import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_receiver.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:flutter_test/flutter_test.dart';

Future<TransferIdentity> identity(String role, String peer) async {
  final certificate = await File('test/fixtures/tls/$role.pem').readAsBytes();
  final privateKey = await File('test/fixtures/tls/$role.key').readAsBytes();
  final ca = await File('test/fixtures/tls/ca.pem').readAsBytes();
  final pem = utf8.decode(
    await File('test/fixtures/tls/$peer.pem').readAsBytes(),
  );
  final fingerprint = sha256
      .convert(base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
      .toString();
  return TransferIdentity(
    certificate: certificate,
    privateKey: privateKey,
    trustedCa: ca,
    peerSha256: fingerprint,
  );
}

Future<int> freePort(InternetAddress address) async {
  final socket = await ServerSocket.bind(address, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  late Directory destination;
  late TransferIdentity serverIdentity;

  setUp(() async {
    destination = await Directory.systemTemp.createTemp('elio_receiver_');
    serverIdentity = await identity('server', 'client');
  });
  tearDown(() async {
    if (await destination.exists()) await destination.delete(recursive: true);
  });

  CompanionReceiverController controller({
    Future<TransferIdentity> Function()? identityProvider,
  }) => CompanionReceiverController(
    identityProvider: identityProvider ?? () async => serverIdentity,
    approve: (_) async => false,
    replayGuard: CompanionReplayGuard(),
  );

  test('binds the selected address and reports the actual endpoint', () async {
    final receiver = controller();
    final port = await freePort(InternetAddress.loopbackIPv4);
    expect(
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        destination: destination,
      ),
      isTrue,
    );
    expect(receiver.phase, ListenerPhase.listening);
    expect(receiver.address, '127.0.0.1');
    expect(receiver.port, port);
    expect(receiver.destinationPath, destination.path);
    await expectLater(
      ServerSocket.bind(InternetAddress.loopbackIPv4, port),
      throwsA(isA<SocketException>()),
    );
    await receiver.stop();
    expect(receiver.phase, ListenerPhase.stopped);
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await probe.close();
    receiver.dispose();
  });

  test('reports a failed bind and remains stopped after cleanup', () async {
    final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final receiver = controller();
    try {
      expect(
        await receiver.start(
          bindAddress: InternetAddress.loopbackIPv4,
          port: blocker.port,
          destination: destination,
        ),
        isFalse,
      );
      expect(receiver.phase, ListenerPhase.failed);
      expect(receiver.error, isA<SocketException>());
      expect(receiver.address, '127.0.0.1');
      expect(receiver.port, blocker.port);
      await receiver.stop();
      expect(receiver.phase, ListenerPhase.stopped);
    } finally {
      await blocker.close();
      receiver.dispose();
    }
  });

  test('rejects duplicate starts and supports repeated start/stop', () async {
    final receiver = controller();
    final port = await freePort(InternetAddress.loopbackIPv4);
    expect(
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        destination: destination,
      ),
      isTrue,
    );
    expect(
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        destination: destination,
      ),
      isFalse,
    );
    expect(receiver.phase, ListenerPhase.listening);
    await receiver.stop();
    await receiver.stop();
    expect(receiver.phase, ListenerPhase.stopped);
    expect(
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        destination: destination,
      ),
      isTrue,
    );
    expect(receiver.phase, ListenerPhase.listening);
    await receiver.stop();
    receiver.dispose();
  });

  test('certificate initialization failure never opens a socket', () async {
    final receiver = controller(
      identityProvider: () async => throw StateError('certificate unavailable'),
    );
    final port = await freePort(InternetAddress.loopbackIPv4);
    expect(
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        destination: destination,
      ),
      isFalse,
    );
    expect(receiver.phase, ListenerPhase.failed);
    expect(receiver.error, isA<StateError>());
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await probe.close();
    receiver.dispose();
  });

  test('dispose releases the listening socket', () async {
    final receiver = controller();
    final port = await freePort(InternetAddress.loopbackIPv4);
    await receiver.start(
      bindAddress: InternetAddress.loopbackIPv4,
      port: port,
      destination: destination,
    );
    receiver.dispose();
    for (var i = 0; i < 50; i++) {
      try {
        final probe = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        await probe.close();
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    fail('Receiver socket was not released after dispose');
  });
}
