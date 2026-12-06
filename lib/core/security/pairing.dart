import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';

import 'device_identity.dart';
import 'device_name.dart';
import 'trusted_devices.dart';

enum PairingStep {
  starting,
  waitingForPeer,
  connected,
  codeDisplayed,
  waitingForConfirmation,
  savingTrust,
  completed,
}

/// The computer did not answer as a pairing listener: nothing is listening on
/// the pairing port, it is unreachable, or it never sent its identity.
class PairingUnavailable implements Exception {
  const PairingUnavailable([this.cause]);
  final Object? cause;
  @override
  String toString() => 'Pairing unavailable${cause == null ? '' : ': $cause'}';
}

/// A pairing is bound to fresh nonces, both certificates and both roles. Each
/// endpoint proves possession of its private key before the code is shown and
/// signs its confirmation, so a network attacker cannot approve on its behalf.
class PairingSession {
  PairingSession({
    required this.identity,
    required this.trust,
    required this.confirm,
    this.localDeviceName,
    this.timeout = const Duration(minutes: 2),
    this.connectTimeout = const Duration(seconds: 8),
    this.peerHelloTimeout = const Duration(seconds: 10),
  });

  final DeviceIdentity identity;
  final TrustedDeviceStore trust;
  final Future<bool> Function(TrustedDevice peer, String code) confirm;
  final String? localDeviceName;
  final Duration timeout;

  /// The initiator gives up on a computer that does not accept the connection
  /// or send its identity within these; the overall [timeout] still bounds the
  /// part where a person has to compare and confirm the code.
  final Duration connectTimeout;
  final Duration peerHelloTimeout;
  ConnectionTask<Socket>? _connecting;
  Socket? _socket;
  ServerSocket? _server;
  bool _cancelled = false;
  final Completer<void> _cancel = Completer<void>();

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancel.complete();
    _connecting?.cancel();
    _socket?.destroy();
    _server?.close();
  }

  Future<TrustedDevice> connect(
    String host,
    int port, {
    void Function(PairingStep step)? onStep,
  }) => _run(() async {
    onStep?.call(PairingStep.starting);
    final Socket socket;
    try {
      final task = await Socket.startConnect(host, port);
      _connecting = task;
      if (_cancelled) task.cancel();
      socket = await task.socket.timeout(
        connectTimeout,
        onTimeout: () {
          task.cancel();
          throw TimeoutException('Connecting timed out', connectTimeout);
        },
      );
    } catch (error) {
      if (_cancelled) throw StateError('Pairing cancelled');
      throw PairingUnavailable(error);
    } finally {
      _connecting = null;
    }
    if (_cancelled) {
      socket.destroy();
      throw StateError('Pairing cancelled');
    }
    _socket = socket;
    onStep?.call(PairingStep.connected);
    return _exchange(
      socket,
      true,
      onStep: onStep,
      helloTimeout: peerHelloTimeout,
    );
  });

  Future<TrustedDevice> listen(
    InternetAddress address,
    int port, {
    void Function(int port)? onListening,
    void Function(PairingStep step)? onStep,
  }) => _run(() async {
    onStep?.call(PairingStep.starting);
    final server = await ServerSocket.bind(address, port);
    _server = server;
    if (_cancelled) {
      await server.close();
      throw StateError('Pairing cancelled');
    }
    onListening?.call(server.port);
    onStep?.call(PairingStep.waitingForPeer);
    final socket = await server.first;
    if (_cancelled) {
      socket.destroy();
      throw StateError('Pairing cancelled');
    }
    _socket = socket;
    onStep?.call(PairingStep.connected);
    return _exchange(socket, false, onStep: onStep);
  });

  Future<TrustedDevice> _run(Future<TrustedDevice> Function() operation) async {
    try {
      return await Future.any<TrustedDevice>([
        operation(),
        _cancel.future.then((_) => throw StateError('Pairing cancelled')),
      ]).timeout(
        timeout,
        onTimeout: () => throw TimeoutException('Pairing expired'),
      );
    } finally {
      cancel();
    }
  }

  Future<TrustedDevice> _exchange(
    Socket socket,
    bool initiator, {
    void Function(PairingStep step)? onStep,
    Duration? helloTimeout,
  }) async {
    final chunks = StreamIterator<Uint8List>(socket);
    final pending = <int>[];
    Future<void> send(Map<String, Object> value) async {
      socket.write('${jsonEncode(value)}\n');
      await socket.flush();
    }

    Future<Map<String, dynamic>> read() async {
      int end;
      while ((end = pending.indexOf(10)) < 0) {
        if (pending.length > 16384) {
          throw const FormatException('Pairing message too large');
        }
        if (!await chunks.moveNext()) {
          throw const FormatException('Pairing connection closed');
        }
        pending.addAll(chunks.current);
      }
      if (end > 16384) {
        throw const FormatException('Pairing message too large');
      }
      final value = jsonDecode(utf8.decode(pending.sublist(0, end)));
      pending.removeRange(0, end + 1);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Invalid pairing message');
      }
      return value;
    }

    final random = Random.secure();
    final sanitizedLocalName = DeviceNameService.sanitize(localDeviceName);
    final hello = <String, Object>{
      'version': 1,
      'role': initiator ? 'initiator' : 'receiver',
      'nonce': base64.encode(List.generate(32, (_) => random.nextInt(256))),
      'dnsName': identity.dnsName,
      'certificate': identity.certificate,
      if (sanitizedLocalName.isNotEmpty) 'deviceName': sanitizedLocalName,
    };
    await send(hello);
    final remote = helloTimeout == null
        ? await read()
        : await read().timeout(
            helloTimeout,
            onTimeout: () => throw const PairingUnavailable('no identity'),
          );
    if ((remote.length != 5 && remote.length != 6) ||
        remote['version'] != 1 ||
        remote['role'] != (initiator ? 'receiver' : 'initiator') ||
        remote['nonce'] is! String ||
        remote['dnsName'] is! String ||
        remote['certificate'] is! String ||
        (remote.length == 6 && remote['deviceName'] is! String) ||
        base64.decode(remote['nonce'] as String).length != 32) {
      throw const FormatException('Invalid pairing identity');
    }
    final rawRemoteName = remote['deviceName'] as String?;
    final sanitizedRemoteName = DeviceNameService.sanitize(rawRemoteName);
    final peer = TrustedDevice(
      dnsName: remote['dnsName'] as String,
      certificate: remote['certificate'] as String,
      deviceName: sanitizedRemoteName.isNotEmpty ? sanitizedRemoteName : null,
    );
    if (peer.dnsName == identity.dnsName) {
      throw StateError('Cannot pair with this identity');
    }
    for (final saved in await trust.list()) {
      if (saved.dnsName == peer.dnsName &&
          saved.fingerprint != peer.fingerprint) {
        throw StateError(
          'Peer identity changed; remove trust before pairing again',
        );
      }
    }
    // Reconstruct in a fixed order rather than trusting JSON map ordering.
    Map<String, Object> canonical(Map<String, dynamic> m) => {
      'version': m['version'] as int,
      'role': m['role'] as String,
      'nonce': m['nonce'] as String,
      'dnsName': m['dnsName'] as String,
      'certificate': m['certificate'] as String,
    };
    var transcript = jsonEncode([
      'elio-pairing-v1',
      initiator ? canonical(hello) : canonical(remote),
      initiator ? canonical(remote) : canonical(hello),
    ]);
    final key = CryptoUtils.rsaPrivateKeyFromPem(identity.privateKey);
    final parsed = X509Utils.x509CertificateFromPem(peer.certificate);
    final publicKeyHex = parsed.tbsCertificate!.subjectPublicKeyInfo.bytes!;
    final publicKey = CryptoUtils.rsaPublicKeyFromDERBytes(
      Uint8List.fromList(
        List.generate(
          publicKeyHex.length ~/ 2,
          (index) => int.parse(
            publicKeyHex.substring(index * 2, index * 2 + 2),
            radix: 16,
          ),
        ),
      ),
    );
    Uint8List message(String purpose, String role) => Uint8List.fromList(
      utf8.encode(jsonEncode([transcript, purpose, role])),
    );
    String sign(String purpose) => base64.encode(
      CryptoUtils.rsaSign(
        key,
        message(purpose, initiator ? 'initiator' : 'receiver'),
      ),
    );
    bool verify(Map<String, dynamic> value, String purpose) =>
        value.length == 2 &&
        value['type'] == purpose &&
        value['signature'] is String &&
        CryptoUtils.rsaVerify(
          publicKey,
          message(purpose, initiator ? 'receiver' : 'initiator'),
          base64.decode(value['signature'] as String),
        );
    final ownProof = sign('proof');
    await send({'type': 'proof', 'signature': ownProof});
    final peerProof = await read();
    if (!verify(peerProof, 'proof')) {
      throw const FormatException('Invalid pairing proof');
    }
    transcript = jsonEncode([
      transcript,
      initiator ? ownProof : peerProof['signature'],
      initiator ? peerProof['signature'] : ownProof,
    ]);
    final digest = sha256.convert(utf8.encode(transcript)).bytes;
    final number = digest
        .take(5)
        .fold<int>(0, (value, byte) => value * 256 + byte);
    final code = number.toRadixString(16).padLeft(10, '0').toUpperCase();
    onStep?.call(PairingStep.codeDisplayed);
    final accepted = await confirm(peer, code);
    if (_cancelled) throw StateError('Pairing cancelled');
    onStep?.call(PairingStep.waitingForConfirmation);
    await send({
      'type': accepted ? 'confirm' : 'decline',
      'signature': sign(accepted ? 'confirm' : 'decline'),
    });
    if (!accepted) throw StateError('Pairing declined');
    if (!verify(await read(), 'confirm')) {
      throw StateError('Peer declined or confirmation was invalid');
    }
    if (_cancelled) throw StateError('Pairing cancelled');
    onStep?.call(PairingStep.savingTrust);
    await trust.rememberVerified(peer, verifiedFingerprint: peer.fingerprint);
    onStep?.call(PairingStep.completed);
    return peer;
  }
}
