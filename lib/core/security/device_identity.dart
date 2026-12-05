import 'dart:convert';
import 'dart:math';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// An exportable key is required by dart:io's SecurityContext. It must be
/// stored using the platform-backed encrypted store, never in plain files.
class DeviceIdentity {
  const DeviceIdentity({
    required this.certificate,
    required this.privateKey,
    required this.dnsName,
  });
  final String certificate;
  final String privateKey;
  final String dnsName;

  String get fingerprint => sha256
      .convert(
        base64.decode(
          certificate.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''),
        ),
      )
      .toString();

  Map<String, String> toJson() => {
    'certificate': certificate,
    'privateKey': privateKey,
    'dnsName': dnsName,
  };

  static DeviceIdentity fromJson(Object? value) {
    if (value is! Map ||
        value['certificate'] is! String ||
        value['privateKey'] is! String ||
        value['dnsName'] is! String ||
        !RegExp(r'^elio-[a-f0-9]{32}\.invalid$')
            .hasMatch(value['dnsName'] as String)) {
      throw const FormatException('Device identity is corrupt');
    }
    final identity = DeviceIdentity(
      certificate: value['certificate'] as String,
      privateKey: value['privateKey'] as String,
      dnsName: value['dnsName'] as String,
    );
    try {
      final key = CryptoUtils.rsaPrivateKeyFromPem(identity.privateKey);
      final parsed = X509Utils.x509CertificateFromPem(identity.certificate);
      final validity = parsed.tbsCertificate?.validity;
      final names = parsed.tbsCertificate?.extensions?.subjectAlternativNames;
      final now = DateTime.now().toUtc();
      if (key.modulus !=
              X509Utils.getModulusFromRSAX509Pem(identity.certificate) ||
          !X509Utils.checkX509Signature(identity.certificate) ||
          validity == null ||
          now.isBefore(validity.notBefore.toUtc()) ||
          now.isAfter(validity.notAfter.toUtc()) ||
          names == null ||
          !names.contains(identity.dnsName)) {
        throw const FormatException('Certificate and key do not match');
      }
    } catch (_) {
      throw const FormatException('Device identity is corrupt');
    }
    return identity;
  }
}

Map<String, String> _generateIdentity(_) {
  final random = Random.secure();
  final hex = List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final hostname = 'elio-$hex.invalid';
  final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
  final private = pair.privateKey as RSAPrivateKey;
  final public = pair.publicKey as RSAPublicKey;
  final csr = X509Utils.generateRsaCsrPem(
    {'CN': hostname},
    private,
    public,
    san: [hostname],
  );
  final cert = X509Utils.generateSelfSignedCertificate(
    private,
    csr,
    3650,
    sans: [hostname],
    cA: true,
    serialNumber: (BigInt.parse(hex, radix: 16) + BigInt.one).toString(),
  );
  return DeviceIdentity(
    certificate: cert,
    privateKey: CryptoUtils.encodeRSAPrivateKeyToPem(private),
    dnsName: hostname,
  ).toJson();
}

class DeviceIdentityStore {
  DeviceIdentityStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  static Future<DeviceIdentity>? _pending;
  static const _key = 'elio_device_identity_v1';

  Future<DeviceIdentity> loadOrCreate() =>
      _pending ??= _loadOrCreate().whenComplete(() => _pending = null);

  Future<DeviceIdentity> _loadOrCreate() async {
    final existing = await _storage.read(key: _key);
    if (existing != null) return DeviceIdentity.fromJson(jsonDecode(existing));
    final generated = await compute(_generateIdentity, null);
    final identity = DeviceIdentity.fromJson(generated);
    await _storage.write(key: _key, value: jsonEncode(identity.toJson()));
    return identity;
  }
}
