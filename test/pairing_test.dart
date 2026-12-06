import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:elio/core/security/device_identity.dart';
import 'package:elio/core/security/pairing.dart';
import 'package:elio/core/security/trusted_devices.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:elio/features/transfers/pairing_screen.dart';
import 'package:elio/features/transfers/transfer_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:file_picker/file_picker.dart' show PlatformFile;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryStorage extends FlutterSecureStorage {
  final values = <String, String>{};
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

final class LocalFile extends PlatformFile {
  LocalFile(this.file);
  final File file;
  @override
  String get name => file.uri.pathSegments.last;
  @override
  Uri get uri => file.uri;
  @override
  Never get xFile => throw UnimplementedError();
  @override
  int? lengthSync() => file.lengthSync();
  @override
  Future<int?> length() async => file.length();
  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();
  @override
  Stream<Uint8List> readAsByteStream() =>
      file.openRead().map(Uint8List.fromList);
}

Future<int> availableLoopbackPort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<void> waitForEnabled(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 200; i++) {
    final button = tester.widget<ButtonStyleButton>(finder);
    if (button.onPressed != null) return;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pump();
  }
  expect(tester.widget<ButtonStyleButton>(finder).onPressed, isNotNull);
}

Future<bool> canBind(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } on SocketException {
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity a, b;
  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    a = await DeviceIdentityStore().loadOrCreate();
    FlutterSecureStorage.setMockInitialValues({});
    b = await DeviceIdentityStore().loadOrCreate();
  });

  test(
    'mutual confirmation persists both identities and permits mTLS transfer',
    () async {
      final storageA = MemoryStorage(), storageB = MemoryStorage();
      final storeA = TrustedDeviceStore(storage: storageA),
          storeB = TrustedDeviceStore(storage: storageB);
      final codes = <String>[];
      Future<bool> confirm(TrustedDevice peer, String code) async {
        codes.add(code);
        return true;
      }

      final receiver = PairingSession(
        identity: b,
        trust: storeB,
        confirm: confirm,
      );
      final sender = PairingSession(
        identity: a,
        trust: storeA,
        confirm: confirm,
      );
      final port = Completer<int>();
      final receiving = receiver.listen(
        InternetAddress.loopbackIPv4,
        0,
        onListening: port.complete,
      );
      final sent = sender.connect('127.0.0.1', await port.future);
      await Future.wait([receiving, sent]);
      expect(codes, hasLength(2));
      expect(codes.first, codes.last);
      final peerB = (await TrustedDeviceStore(storage: storageA).list()).single;
      final peerA = (await TrustedDeviceStore(storage: storageB).list()).single;
      expect(peerB.fingerprint, b.fingerprint);
      expect(peerA.fingerprint, a.fingerprint);
      TransferIdentity config(DeviceIdentity own, TrustedDevice peer) =>
          TransferIdentity(
            certificate: utf8.encode(own.certificate),
            privateKey: utf8.encode(own.privateKey),
            trustedCa: utf8.encode(peer.certificate),
            peerSha256: peer.fingerprint,
          );
      final serverIdentity = config(b, peerA),
          clientIdentity = config(a, peerB);
      final dir = await Directory.systemTemp.createTemp('elio_pair_test_');
      final source = File('${dir.path}/source');
      await source.writeAsString('paired transfer');
      final target = await Directory('${dir.path}/target').create();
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
            destination: target,
            maxBytes: 100,
            onOffer: (_) async => true,
          ),
        );
        await NetworkTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          tlsServerName: peerB.dnsName,
          identity: clientIdentity,
          file: source,
          name: 'photo.jpg',
        );
        expect(await (await received).readAsString(), 'paired transfer');
      } finally {
        await listener.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test('pairing exchanges and persists advertised device names with backward compatibility', () async {
    final storageA = MemoryStorage(), storageB = MemoryStorage();
    final storeA = TrustedDeviceStore(storage: storageA),
        storeB = TrustedDeviceStore(storage: storageB);
    final confirmedPeers = <TrustedDevice>[];

    final receiver = PairingSession(
      identity: b,
      trust: storeB,
      confirm: (peer, code) async {
        confirmedPeers.add(peer);
        return true;
      },
      localDeviceName: 'Google Pixel 8',
    );
    final sender = PairingSession(
      identity: a,
      trust: storeA,
      confirm: (peer, code) async {
        confirmedPeers.add(peer);
        return true;
      },
      localDeviceName: 'DESKTOP-WIN11',
    );

    final port = Completer<int>();
    final receiving = receiver.listen(
      InternetAddress.loopbackIPv4,
      0,
      onListening: port.complete,
    );
    final sent = sender.connect('127.0.0.1', await port.future);
    await Future.wait([receiving, sent]);

    expect(confirmedPeers.any((p) => p.deviceName == 'Google Pixel 8'), isTrue);
    expect(confirmedPeers.any((p) => p.deviceName == 'DESKTOP-WIN11'), isTrue);

    final savedOnA = (await storeA.list()).single;
    final savedOnB = (await storeB.list()).single;
    expect(savedOnA.deviceName, 'Google Pixel 8');
    expect(savedOnA.displayNameOrFallback, 'Google Pixel 8');
    expect(savedOnB.deviceName, 'DESKTOP-WIN11');
    expect(savedOnB.displayNameOrFallback, 'DESKTOP-WIN11');
  });

  for (final declineSender in [true, false]) {
    test(
      declineSender
          ? 'sender rejects mismatched code'
          : 'receiver declines pairing',
      () async {
        final storeA = TrustedDeviceStore(storage: MemoryStorage()),
            storeB = TrustedDeviceStore(storage: MemoryStorage());
        final receiver = PairingSession(
          identity: b,
          trust: storeB,
          confirm: (_, _) async => declineSender,
        );
        final sender = PairingSession(
          identity: a,
          trust: storeA,
          confirm: (_, _) async => !declineSender,
        );
        final port = Completer<int>();
        final receiving = receiver.listen(
          InternetAddress.loopbackIPv4,
          0,
          onListening: port.complete,
        );
        final receiveFailure = expectLater(receiving, throwsA(anything));
        final sending = sender.connect('127.0.0.1', await port.future);
        await expectLater(sending, throwsA(anything));
        await receiveFailure;
        expect(await storeA.list(), isEmpty);
        expect(await storeB.list(), isEmpty);
      },
    );
  }

  test('cancel and timeout close waiting sessions without saving', () async {
    final store = TrustedDeviceStore(storage: MemoryStorage());
    final session = PairingSession(
      identity: a,
      trust: store,
      confirm: (_, _) async => true,
    );
    final port = Completer<int>();
    final waiting = session.listen(
      InternetAddress.loopbackIPv4,
      0,
      onListening: port.complete,
    );
    final failure = expectLater(waiting, throwsA(anything));
    await port.future;
    session.cancel();
    await failure;
    final timeout = PairingSession(
      identity: a,
      trust: store,
      confirm: (_, _) async => true,
      timeout: const Duration(milliseconds: 50),
    );
    await expectLater(
      timeout.listen(InternetAddress.loopbackIPv4, 0),
      throwsA(isA<TimeoutException>()),
    );
    expect(await store.list(), isEmpty);
  });

  test('cancelling while confirmation is open cannot save trust', () async {
    final storeA = TrustedDeviceStore(storage: MemoryStorage());
    final storeB = TrustedDeviceStore(storage: MemoryStorage());
    final decision = Completer<bool>();
    final bothPrompted = Completer<void>();
    var prompts = 0;
    Future<bool> confirm(TrustedDevice peer, String code) {
      if (++prompts == 2) bothPrompted.complete();
      return decision.future;
    }

    final receiver = PairingSession(
      identity: b,
      trust: storeB,
      confirm: confirm,
    );
    final sender = PairingSession(identity: a, trust: storeA, confirm: confirm);
    final port = Completer<int>();
    final receiving = receiver.listen(
      InternetAddress.loopbackIPv4,
      0,
      onListening: port.complete,
    );
    final receivingFailure = expectLater(receiving, throwsA(anything));
    final sending = sender.connect('127.0.0.1', await port.future);
    final sendingFailure = expectLater(sending, throwsA(anything));
    await bothPrompted.future.timeout(const Duration(seconds: 5));
    receiver.cancel();
    decision.complete(true);
    await Future.wait([receivingFailure, sendingFailure]);
    expect(await storeA.list(), isEmpty);
    expect(await storeB.list(), isEmpty);
  });

  test(
    'a captured identity proof cannot be replayed in a new session',
    () async {
      final storeA = TrustedDeviceStore(storage: MemoryStorage());
      final storeB = TrustedDeviceStore(storage: MemoryStorage());
      final receiver = PairingSession(
        identity: b,
        trust: storeB,
        confirm: (_, _) async => true,
      );
      final sender = PairingSession(
        identity: a,
        trust: storeA,
        confirm: (_, _) async => true,
      );
      final port = Completer<int>();
      final receiving = receiver.listen(
        InternetAddress.loopbackIPv4,
        0,
        onListening: port.complete,
      );
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final captured = <int>[];
      final proxyDone = Completer<void>();
      proxy.listen((incoming) async {
        final outgoing = await Socket.connect('127.0.0.1', await port.future);
        incoming.listen(
          (data) {
            captured.addAll(data);
            outgoing.add(data);
          },
          onDone: () {
            outgoing.destroy();
          },
        );
        outgoing.listen(
          incoming.add,
          onDone: () {
            incoming.destroy();
            proxyDone.complete();
          },
        );
      });
      try {
        await sender.connect('127.0.0.1', proxy.port);
        await receiving;
        await proxyDone.future.timeout(const Duration(seconds: 5));
      } finally {
        await proxy.close();
      }
      final messages = utf8.decode(captured).split('\n');
      expect(messages.length, greaterThanOrEqualTo(3));
      final replayStore = TrustedDeviceStore(storage: MemoryStorage());
      var prompted = false;
      final replayReceiver = PairingSession(
        identity: b,
        trust: replayStore,
        confirm: (_, _) async {
          prompted = true;
          return true;
        },
      );
      final replayPort = Completer<int>();
      final replay = replayReceiver.listen(
        InternetAddress.loopbackIPv4,
        0,
        onListening: replayPort.complete,
      );
      final failed = expectLater(replay, throwsFormatException);
      final attacker = await Socket.connect(
        '127.0.0.1',
        await replayPort.future,
      );
      attacker.write('${messages[0]}\n${messages[1]}\n');
      await attacker.flush();
      await failed;
      attacker.destroy();
      expect(prompted, isFalse);
      expect(await replayStore.list(), isEmpty);
    },
  );

  test('rejects a replacement certificate for a known identity', () async {
    final pair = CryptoUtils.generateRSAKeyPair();
    final key = pair.privateKey as RSAPrivateKey;
    final csr = X509Utils.generateRsaCsrPem(
      {'CN': b.dnsName},
      key,
      pair.publicKey as RSAPublicKey,
      san: [b.dnsName],
    );
    final replacement = DeviceIdentity(
      certificate: X509Utils.generateSelfSignedCertificate(
        key,
        csr,
        30,
        sans: [b.dnsName],
        cA: true,
      ),
      privateKey: CryptoUtils.encodeRSAPrivateKeyToPem(key),
      dnsName: b.dnsName,
    );
    final storeA = TrustedDeviceStore(storage: MemoryStorage()),
        storeB = TrustedDeviceStore(storage: MemoryStorage());
    final trusted = TrustedDevice(
      dnsName: b.dnsName,
      certificate: b.certificate,
    );
    await storeA.rememberVerified(
      trusted,
      verifiedFingerprint: trusted.fingerprint,
    );
    final receiver = PairingSession(
      identity: replacement,
      trust: storeB,
      confirm: (_, _) async => true,
    );
    final sender = PairingSession(
      identity: a,
      trust: storeA,
      confirm: (_, _) async => true,
    );
    final port = Completer<int>();
    final receiving = receiver.listen(
      InternetAddress.loopbackIPv4,
      0,
      onListening: port.complete,
    );
    final failure = expectLater(receiving, throwsA(anything));
    await expectLater(
      sender.connect('127.0.0.1', await port.future),
      throwsStateError,
    );
    await failure;
    expect((await storeA.list()).single.fingerprint, b.fingerprint);
    expect(await storeB.list(), isEmpty);
  });

  testWidgets('receiver UI displays and confirms the peer code', (
    tester,
  ) async {
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({
        'elio_device_identity_v1': jsonEncode(b.toJson()),
      });
      final port = await availableLoopbackPort();
      await tester.pumpWidget(
        MaterialApp(
          home: PairingScreen(port: port, bindAddress: '127.0.0.1'),
        ),
      );
      final startButton = find.byKey(const ValueKey('pairing-start'));
      await waitForEnabled(tester, startButton);
      await tester.ensureVisible(startButton);
      await tester.pump();
      await tester.tap(startButton);
      for (
        var i = 0;
        i < 100 &&
            find.textContaining('Waiting for a request').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(find.textContaining('Waiting for a request'), findsOneWidget);
      final code = Completer<String>();
      final sender = PairingSession(
        identity: a,
        trust: TrustedDeviceStore(storage: MemoryStorage()),
        confirm: (_, value) async {
          code.complete(value);
          return true;
        },
      );
      final connecting = sender.connect('127.0.0.1', port);
      for (
        var i = 0;
        i < 100 && find.text('Confirm pairing request').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(find.text('Confirm pairing request'), findsOneWidget);
      expect(find.textContaining(await code.future), findsOneWidget);
      await tester.tap(find.text('Codes match'));
      await tester.pump();
      await connecting;
      for (
        var i = 0;
        i < 100 &&
            find
                .text('Pairing completed successfully. Device added.')
                .evaluate()
                .isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(
        find.text('Pairing completed successfully. Device added.'),
        findsOneWidget,
      );
      expect(
        (await TrustedDeviceStore().list()).single.fingerprint,
        a.fingerprint,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('pairing when the computer is not in pairing mode', () {
    PairingSession initiator({
      Duration peerHelloTimeout = const Duration(seconds: 10),
    }) => PairingSession(
      identity: a,
      trust: TrustedDeviceStore(storage: MemoryStorage()),
      confirm: (_, _) async => true,
      peerHelloTimeout: peerHelloTimeout,
    );

    test('nothing listening: fails fast with PairingUnavailable', () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final clock = Stopwatch()..start();
      await expectLater(
        initiator().connect('127.0.0.1', port),
        throwsA(isA<PairingUnavailable>()),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('a peer that accepts but never speaks times out', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      server.listen(held.add);
      addTearDown(() async {
        for (final socket in held) {
          socket.destroy();
        }
        await server.close();
      });
      final clock = Stopwatch()..start();
      await expectLater(
        initiator(
          peerHelloTimeout: const Duration(milliseconds: 300),
        ).connect('127.0.0.1', server.port),
        throwsA(isA<PairingUnavailable>()),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('cancel interrupts the wait at once', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      server.listen(held.add);
      addTearDown(() async {
        for (final socket in held) {
          socket.destroy();
        }
        await server.close();
      });
      final session = initiator();
      final clock = Stopwatch()..start();
      final result = expectLater(
        session.connect('127.0.0.1', server.port),
        throwsA(anything),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      session.cancel();
      await result;
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    testWidgets('sender UI explains that pairing is not running and stays usable', (
      tester,
    ) async {
      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({
          'elio_device_identity_v1': jsonEncode(a.toJson()),
        });
        final port = await availableLoopbackPort();
        await tester.pumpWidget(MaterialApp(home: PairingScreen(port: port)));
        final hostField = find.byKey(const ValueKey('pairing-host'));
        await tester.ensureVisible(hostField);
        await tester.enterText(hostField, '127.0.0.1');
        final connectButton = find.byKey(const ValueKey('pairing-connect'));
        await waitForEnabled(tester, connectButton);
        await tester.ensureVisible(connectButton);
        await tester.pump();
        await tester.tap(connectButton);
        for (
          var i = 0;
          i < 100 && find.textContaining('Pairing is not running').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Pairing is not running'), findsOneWidget);
        await waitForEnabled(tester, connectButton);
        await tester.pumpWidget(const SizedBox());
      });
    });
  });

  testWidgets('sender UI connects and confirms the receiver code', (
    tester,
  ) async {
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({
        'elio_device_identity_v1': jsonEncode(a.toJson()),
      });
      final code = Completer<String>();
      final receiver = PairingSession(
        identity: b,
        trust: TrustedDeviceStore(storage: MemoryStorage()),
        confirm: (_, value) async {
          code.complete(value);
          return true;
        },
      );
      final listening = Completer<int>();
      final port = await availableLoopbackPort();
      final receiving = receiver.listen(
        InternetAddress.loopbackIPv4,
        port,
        onListening: listening.complete,
      );
      await listening.future;
      await tester.pumpWidget(MaterialApp(home: PairingScreen(port: port)));
      final hostField = find.byKey(const ValueKey('pairing-host'));
      await tester.ensureVisible(hostField);
      await tester.enterText(hostField, '127.0.0.1');
      final connectButton = find.byKey(const ValueKey('pairing-connect'));
      await waitForEnabled(tester, connectButton);
      await tester.ensureVisible(connectButton);
      await tester.pump();
      await tester.tap(connectButton);
      for (
        var i = 0;
        i < 100 && find.text('Confirm pairing request').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(find.text('Confirm pairing request'), findsOneWidget);
      expect(find.textContaining(await code.future), findsOneWidget);
      await tester.tap(find.text('Codes match'));
      await tester.pump();
      await receiving;
      for (
        var i = 0;
        i < 100 &&
            find
                .text('Pairing completed successfully. Device added.')
                .evaluate()
                .isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(
        find.text('Pairing completed successfully. Device added.'),
        findsOneWidget,
      );
      expect(
        (await TrustedDeviceStore().list()).single.fingerprint,
        b.fingerprint,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('transfer UI uses the saved peer and local identity', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final peer = TrustedDevice(
        dnsName: b.dnsName,
        certificate: b.certificate,
      );
      FlutterSecureStorage.setMockInitialValues({
        'elio_device_identity_v1': jsonEncode(a.toJson()),
        'elio_trusted_devices_v1': jsonEncode([peer.toJson()]),
      });
      final remote = TransferIdentity(
        certificate: utf8.encode(b.certificate),
        privateKey: utf8.encode(b.privateKey),
        trustedCa: utf8.encode(a.certificate),
        peerSha256: a.fingerprint,
      );
      final dir = await Directory.systemTemp.createTemp('elio_paired_ui_');
      final source = File('${dir.path}/photo.jpg');
      await source.writeAsString('paired UI transfer');
      final target = await Directory('${dir.path}/target').create();
      final listener = await NetworkTransfer.bind(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: remote,
      );
      try {
        final receiving = listener.first.then(
          (socket) => NetworkTransfer.receive(
            socket: socket,
            identity: remote,
            destination: target,
            maxBytes: 1024,
            onOffer: (_) async => true,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(home: TransferScreen(selectedFile: LocalFile(source))),
        );
        for (
          var i = 0;
          i < 100 && find.text('Paired device').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.text('Paired device'), findsOneWidget);
        expect(find.text('Import certificate'), findsNothing);
        await tester.enterText(
          find.byType(TextField).at(0),
          '${listener.port}',
        );
        await tester.enterText(find.byType(TextField).at(1), '127.0.0.1');
        await tester.tap(find.text('Send file'));
        final result = await receiving.timeout(const Duration(seconds: 10));
        expect(await result.readAsString(), 'paired UI transfer');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
        expect(find.text('Transfer complete.'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await listener.close();
        await dir.delete(recursive: true);
      }
    });
  });

  testWidgets(
    'auto-started pairing listener binds, reports, stops and restarts',
    (tester) async {
      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({
          'elio_device_identity_v1': jsonEncode(b.toJson()),
        });
        final port = await availableLoopbackPort();
        await tester.pumpWidget(
          MaterialApp(
            home: PairingScreen(
              port: port,
              autoStartListening: true,
              bindAddress: '127.0.0.1',
            ),
          ),
        );
        for (
          var i = 0;
          i < 250 &&
              find.textContaining('Waiting for a request').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Waiting for a request'), findsOneWidget);
        expect(find.text(b.fingerprint), findsOneWidget);
        expect(find.textContaining('Pairing: Listening'), findsOneWidget);
        expect(await canBind(port), isFalse);

        final stopButton = find.byKey(const ValueKey('pairing-stop'));
        await tester.ensureVisible(stopButton);
        await tester.pump();
        await tester.tap(stopButton);
        for (
          var i = 0;
          i < 150 && find.textContaining('Pairing: Stopped').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Pairing: Stopped'), findsOneWidget);
        for (var i = 0; i < 100 && !await canBind(port); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(await canBind(port), isTrue);

        final startButton = find.byKey(const ValueKey('pairing-start'));
        await waitForEnabled(tester, startButton);
        await tester.ensureVisible(startButton);
        await tester.pump();
        await tester.tap(startButton);
        for (
          var i = 0;
          i < 150 &&
              find.textContaining('Waiting for a request').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Pairing: Listening'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pairing-stop')));
        await tester.pumpWidget(const SizedBox());
      });
    },
  );

  testWidgets('pairing startup failure is shown in the listener state', (
    tester,
  ) async {
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({
        'elio_device_identity_v1': jsonEncode(b.toJson()),
      });
      final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: PairingScreen(
              port: blocker.port,
              autoStartListening: true,
              bindAddress: '127.0.0.1',
            ),
          ),
        );
        for (
          var i = 0;
          i < 200 && find.textContaining('Pairing: Failed').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Pairing: Failed'), findsOneWidget);
        expect(
          find.textContaining('Port ${blocker.port} is already in use'),
          findsOneWidget,
        );
      } finally {
        await blocker.close();
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('certificate initialization failure disables pairing', (
    tester,
  ) async {
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({
        'elio_device_identity_v1': '{"broken":true}',
      });
      await tester.pumpWidget(
        MaterialApp(
          home: PairingScreen(
            port: 49328,
            autoStartListening: true,
            bindAddress: '127.0.0.1',
          ),
        ),
      );
      for (
        var i = 0;
        i < 150 &&
            find
                .textContaining('Certificate could not be loaded')
                .evaluate()
                .isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      expect(
        find.textContaining('Certificate could not be loaded'),
        findsOneWidget,
      );
      expect(find.textContaining('Pairing: Failed'), findsOneWidget);
      final start = find.byKey(const ValueKey('pairing-start'));
      expect(tester.widget<ButtonStyleButton>(start).onPressed, isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets(
    'listener shuts down after success, shows Completed state and next steps',
    (tester) async {
      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({
          'elio_device_identity_v1': jsonEncode(b.toJson()),
        });
        final port = await availableLoopbackPort();
        TrustedDevice? returnedPeer;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                key: const ValueKey('open-pairing'),
                onPressed: () async {
                  returnedPeer = await Navigator.of(context).push<TrustedDevice>(
                    MaterialPageRoute(
                      builder: (_) => PairingScreen(
                        port: port,
                        autoStartListening: true,
                        bindAddress: '127.0.0.1',
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('open-pairing')));
        await tester.pumpAndSettle();

        for (
          var i = 0;
          i < 100 &&
              find.textContaining('Waiting for a request').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Pairing: Listening'), findsOneWidget);

        final code = Completer<String>();
        final sender = PairingSession(
          identity: a,
          trust: TrustedDeviceStore(storage: MemoryStorage()),
          confirm: (_, value) async {
            code.complete(value);
            return true;
          },
        );
        final connecting = sender.connect('127.0.0.1', port);
        for (
          var i = 0;
          i < 100 && find.text('Confirm pairing request').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.text('Confirm pairing request'), findsOneWidget);
        await tester.tap(find.text('Codes match'));
        await tester.pump();
        await connecting;

        for (
          var i = 0;
          i < 100 &&
              find
                  .text('Pairing completed successfully. Device added.')
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }

        // Verify card shows Completed state, not Stopped
        expect(find.textContaining('Pairing: Completed'), findsOneWidget);
        expect(
          find.text('Pairing completed successfully. Device added.'),
          findsOneWidget,
        );

        // Verify next steps guidance is displayed
        expect(find.text('Next steps to receive files'), findsOneWidget);
        expect(find.text('1. The phone is paired.'), findsOneWidget);

        // Verify the temporary pairing listener on port is shut down
        for (var i = 0; i < 50 && !await canBind(port); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(await canBind(port), isTrue);

        // Verify trusted device was persisted
        final saved = await TrustedDeviceStore().list();
        expect(saved.any((d) => d.fingerprint == a.fingerprint), isTrue);

        // Tap Done to pop and verify returned peer
        final doneButton = find.byKey(const ValueKey('pairing-done'));
        await tester.ensureVisible(doneButton);
        await tester.pump();
        await tester.tap(doneButton);
        await tester.pumpAndSettle();
        expect(returnedPeer, isNotNull);
        expect(returnedPeer!.fingerprint, a.fingerprint);
      });
    },
  );

  testWidgets(
    'stopping pairing mode without completion shows clear stopped status',
    (tester) async {
      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({
          'elio_device_identity_v1': jsonEncode(b.toJson()),
        });
        final port = await availableLoopbackPort();
        await tester.pumpWidget(
          MaterialApp(
            home: PairingScreen(
              port: port,
              autoStartListening: true,
              bindAddress: '127.0.0.1',
            ),
          ),
        );
        for (
          var i = 0;
          i < 100 &&
              find.textContaining('Waiting for a request').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Pairing: Listening'), findsOneWidget);

        final stopButton = find.byKey(const ValueKey('pairing-stop'));
        await tester.ensureVisible(stopButton);
        await tester.pump();
        await tester.tap(stopButton);
        for (
          var i = 0;
          i < 100 &&
              find
                  .text('Pairing mode stopped without completion.')
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(
          find.text('Pairing mode stopped without completion.'),
          findsOneWidget,
        );
        expect(find.textContaining('Pairing: Stopped'), findsOneWidget);
        expect(await canBind(port), isTrue);
      });
    },
  );

  testWidgets(
    'Russian localization displays correct status and next steps',
    (tester) async {
      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({
          'elio_device_identity_v1': jsonEncode(b.toJson()),
        });
        final port = await availableLoopbackPort();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('ru'), Locale('en')],
            locale: const Locale('ru'),
            home: PairingScreen(
              port: port,
              autoStartListening: true,
              bindAddress: '127.0.0.1',
            ),
          ),
        );
        for (
          var i = 0;
          i < 100 && find.textContaining('Сопряжение: Ожидание').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Сопряжение: Ожидание'), findsOneWidget);

        final stopButton = find.byKey(const ValueKey('pairing-stop'));
        await tester.ensureVisible(stopButton);
        await tester.pump();
        await tester.tap(stopButton);
        for (
          var i = 0;
          i < 100 &&
              find
                  .text('Режим сопряжения остановлен без завершения.')
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(
          find.text('Режим сопряжения остановлен без завершения.'),
          findsOneWidget,
        );
        expect(find.textContaining('Сопряжение: Остановлено'), findsOneWidget);
      });
    },
  );
}
