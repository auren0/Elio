import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:elio/core/security/device_identity.dart';
import 'package:elio/core/security/device_name.dart';
import 'package:elio/core/security/trusted_devices.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('generates a unique identity once and reloads it', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final first = await DeviceIdentityStore().loadOrCreate();
    final second = await DeviceIdentityStore().loadOrCreate();
    expect(first.fingerprint, second.fingerprint);
    expect(first.privateKey, second.privateKey);
    expect(first.dnsName, second.dnsName);
    FlutterSecureStorage.setMockInitialValues({});
    final other = await DeviceIdentityStore().loadOrCreate();
    expect(other.fingerprint, isNot(first.fingerprint));
  });
  test('does not silently replace corrupt stored credentials', () async {
    FlutterSecureStorage.setMockInitialValues({
      'elio_device_identity_v1': '{bad',
    });
    await expectLater(
      DeviceIdentityStore().loadOrCreate(),
      throwsFormatException,
    );
    expect(
      await const FlutterSecureStorage().read(key: 'elio_device_identity_v1'),
      '{bad',
    );
  });

  test(
    'persists only explicitly verified peers and supports removing trust',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final identity = await DeviceIdentityStore().loadOrCreate();
      final peer = TrustedDevice(
        dnsName: identity.dnsName,
        certificate: identity.certificate,
      );
      final store = TrustedDeviceStore();
      await expectLater(
        store.rememberVerified(peer, verifiedFingerprint: 'wrong'),
        throwsFormatException,
      );
      expect(await store.list(), isEmpty);
      await store.rememberVerified(peer, verifiedFingerprint: peer.fingerprint);
      expect(
        (await TrustedDeviceStore().list()).single.fingerprint,
        peer.fingerprint,
      );
      final pair = CryptoUtils.generateRSAKeyPair();
      final key = pair.privateKey as RSAPrivateKey;
      final public = pair.publicKey as RSAPublicKey;
      final csr = X509Utils.generateRsaCsrPem(
        {'CN': peer.dnsName},
        key,
        public,
        san: [peer.dnsName],
      );
      final replacement = TrustedDevice(
        dnsName: peer.dnsName,
        certificate: X509Utils.generateSelfSignedCertificate(
          key,
          csr,
          30,
          sans: [peer.dnsName],
          cA: true,
        ),
      );
      await expectLater(
        store.rememberVerified(
          replacement,
          verifiedFingerprint: replacement.fingerprint,
        ),
        throwsStateError,
      );
      expect((await store.list()).single.fingerprint, peer.fingerprint);
      await store.remove(peer.dnsName);
      expect(await TrustedDeviceStore().list(), isEmpty);
    },
  );

  test('TrustedDevice supports friendly names, endpoint memory and backward compatibility', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final identity = await DeviceIdentityStore().loadOrCreate();
    final peer = TrustedDevice(
      dnsName: identity.dnsName,
      certificate: identity.certificate,
    );
    expect(peer.displayNameOrFallback, contains('Device ('));
    expect(peer.lastHost, isNull);
    expect(peer.lastPort, isNull);

    final store = TrustedDeviceStore();
    await store.rememberVerified(peer, verifiedFingerprint: peer.fingerprint);
    await store.updateDisplayName(peer.dnsName, 'Living Room PC');
    await store.updateEndpoint(peer.dnsName, host: '192.168.0.131', port: 49329);

    final list = await store.list();
    expect(list.single.displayName, 'Living Room PC');
    expect(list.single.displayNameOrFallback, 'Living Room PC');
    expect(list.single.lastHost, '192.168.0.131');
    expect(list.single.lastPort, 49329);
    expect(list.single.lastSeen, isNotNull);

    // Re-verifying updates metadata without throwing
    final updatedPeer = list.single.copyWith(displayName: 'Living Room Desktop');
    await store.rememberVerified(updatedPeer, verifiedFingerprint: peer.fingerprint);
    expect((await store.list()).single.displayName, 'Living Room Desktop');
  });

  test('DeviceNameService sanitizes input and discovers local name', () async {
    expect(DeviceNameService.sanitize(null), '');
    expect(DeviceNameService.sanitize(''), '');
    expect(DeviceNameService.sanitize('  Valid Name  '), 'Valid Name');
    expect(DeviceNameService.sanitize('Name\x00With\x1FControl\x7FChars'), 'NameWithControlChars');
    expect(
      DeviceNameService.sanitize('A' * 100),
      'A' * 64,
    );

    final localName = await DeviceNameService.getLocalDeviceName();
    expect(localName, isNotEmpty);
    if (Platform.isWindows) {
      expect(localName, isNot('Android Phone'));
    }
  });

  test('TrustedDevice implements 4-level display priority correctly', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final identity = await DeviceIdentityStore().loadOrCreate();

    // Level 4: Shortened ID (last resort)
    final d4 = TrustedDevice(
      dnsName: identity.dnsName,
      certificate: identity.certificate,
    );
    expect(d4.displayNameWithFallback(), 'Device (${identity.dnsName.substring(5, 13)})');

    // Level 3: Platform fallback
    expect(d4.displayNameWithFallback(platformFallback: 'Windows PC'), 'Windows PC');

    // Level 2: Authenticated device name overrides platform fallback and ID
    final d2 = d4.copyWith(deviceName: 'Pixel 8');
    expect(d2.displayNameWithFallback(platformFallback: 'Windows PC'), 'Pixel 8');

    // Level 1: User-defined custom nickname overrides all
    final d1 = d2.copyWith(customName: 'Office Phone');
    expect(d1.displayNameWithFallback(platformFallback: 'Windows PC'), 'Office Phone');

    // Clearing custom nickname reverts to deviceName
    final dCleared = d1.copyWith(customName: '');
    expect(dCleared.displayNameWithFallback(platformFallback: 'Windows PC'), 'Pixel 8');
  });

  test('TrustedDeviceStore updates device name and custom nickname independently', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final identity = await DeviceIdentityStore().loadOrCreate();
    final store = TrustedDeviceStore();

    final peer = TrustedDevice(
      dnsName: identity.dnsName,
      certificate: identity.certificate,
      deviceName: 'Pixel 8',
    );
    await store.rememberVerified(peer, verifiedFingerprint: peer.fingerprint);

    expect((await store.list()).single.displayNameOrFallback, 'Pixel 8');

    // User sets nickname
    await store.updateCustomName(peer.dnsName, 'My Main Phone');
    expect((await store.list()).single.displayNameOrFallback, 'My Main Phone');
    expect((await store.list()).single.deviceName, 'Pixel 8');

    // Device advertises new name during re-pairing or transfer
    await store.updateDeviceName(peer.dnsName, 'Pixel 9 Pro');
    // Nickname still takes priority
    expect((await store.list()).single.displayNameOrFallback, 'My Main Phone');
    expect((await store.list()).single.deviceName, 'Pixel 9 Pro');

    // User clears nickname -> reverts to advertised name
    await store.updateCustomName(peer.dnsName, null);
    expect((await store.list()).single.displayNameOrFallback, 'Pixel 9 Pro');
  });

  test(
    'generated identities support verified TLS with a stable DNS name',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await DeviceIdentityStore().loadOrCreate();
      FlutterSecureStorage.setMockInitialValues({});
      final client = await DeviceIdentityStore().loadOrCreate();
      TransferIdentity trust(DeviceIdentity own, DeviceIdentity peer) =>
          TransferIdentity(
            certificate: utf8.encode(own.certificate),
            privateKey: utf8.encode(own.privateKey),
            trustedCa: utf8.encode(peer.certificate),
            peerSha256: peer.fingerprint,
          );
      final serverIdentity = trust(server, client);
      final clientIdentity = trust(client, server);
      final dir = await Directory.systemTemp.createTemp('elio_identity_');
      final src = File('${dir.path}/source.jpg');
      await src.writeAsString('identity test');
      final target = await Directory('${dir.path}/target').create();
      final listener = await NetworkTransfer.bind(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: serverIdentity,
      );
      try {
        final receiving = listener.first.then(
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
          tlsServerName: server.dnsName,
          identity: clientIdentity,
          file: src,
          name: 'photo.jpg',
        );
        expect(await (await receiving).readAsString(), 'identity test');
        final other = await NetworkTransfer.bind(
          address: InternetAddress.loopbackIPv4,
          port: 0,
          identity: serverIdentity,
        );
        final subscription = other.listen(
          (socket) => socket.destroy(),
          onError: (Object _) {},
        );
        try {
          await expectLater(
            NetworkTransfer.send(
              host: '127.0.0.1',
              port: other.port,
              tlsServerName: 'wrong.invalid',
              identity: clientIdentity,
              file: src,
              name: 'photo.jpg',
            ),
            throwsA(isA<HandshakeException>()),
          );
        } finally {
          await subscription.cancel();
          await other.close();
        }
      } finally {
        await listener.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
