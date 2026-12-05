import 'dart:convert';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class TrustedDevice {
  TrustedDevice({
    required this.dnsName,
    required this.certificate,
    this.customName,
    this.deviceName,
    String? displayName,
    this.lastHost,
    this.lastPort,
    this.lastSeen,
  }) : _legacyDisplayName = displayName {
    if (!RegExp(r'^elio-[a-f0-9]{32}\.invalid$').hasMatch(dnsName)) {
      throw const FormatException('Invalid device identity');
    }
    try {
      final parsed = X509Utils.x509CertificateFromPem(certificate);
      if (!(parsed.tbsCertificate?.extensions?.subjectAlternativNames?.contains(
                dnsName,
              ) ??
              false) ||
          !X509Utils.checkX509Signature(certificate)) {
        throw const FormatException('Invalid peer certificate');
      }
    } catch (_) {
      throw const FormatException('Invalid peer certificate');
    }
  }

  final String dnsName;
  final String certificate;

  /// User-defined custom nickname (Priority 1).
  final String? customName;

  /// Authenticated device-provided name (Priority 2).
  final String? deviceName;

  final String? _legacyDisplayName;
  final String? lastHost;
  final int? lastPort;
  final DateTime? lastSeen;

  String? get effectiveCustomName {
    final c = customName?.trim();
    if (c != null && c.isNotEmpty) return c;
    final legacy = _legacyDisplayName?.trim();
    if (legacy != null && legacy.isNotEmpty && deviceName == null) {
      return legacy;
    }
    return null;
  }

  String? get effectiveDeviceName {
    final d = deviceName?.trim();
    if (d != null && d.isNotEmpty) return d;
    return null;
  }

  /// Returns the highest-priority display name:
  /// 1. User-defined custom nickname
  /// 2. Authenticated device-provided name
  /// 3. Safe platform/model fallback (if provided)
  /// 4. Shortened stable device identifier
  String displayNameWithFallback({String? platformFallback}) {
    final custom = effectiveCustomName;
    if (custom != null && custom.isNotEmpty) return custom;

    final device = effectiveDeviceName;
    if (device != null && device.isNotEmpty) return device;

    if (platformFallback != null && platformFallback.trim().isNotEmpty) {
      return platformFallback.trim();
    }

    final snippet = dnsName.startsWith('elio-') && dnsName.length >= 13
        ? dnsName.substring(5, 13)
        : dnsName;
    return 'Device ($snippet)';
  }

  String get displayNameOrFallback => displayNameWithFallback();

  /// Legacy getter for backwards compatibility.
  String? get displayName =>
      effectiveCustomName ?? effectiveDeviceName ?? _legacyDisplayName;

  TrustedDevice copyWith({
    String? customName,
    bool clearCustomName = false,
    String? deviceName,
    bool clearDeviceName = false,
    String? displayName,
    String? lastHost,
    int? lastPort,
    DateTime? lastSeen,
  }) => TrustedDevice(
    dnsName: dnsName,
    certificate: certificate,
    customName: clearCustomName
        ? null
        : (customName ?? (displayName ?? this.customName)),
    deviceName: clearDeviceName ? null : (deviceName ?? this.deviceName),
    displayName: displayName ?? (clearCustomName ? null : _legacyDisplayName),
    lastHost: lastHost ?? this.lastHost,
    lastPort: lastPort ?? this.lastPort,
    lastSeen: lastSeen ?? this.lastSeen,
  );

  String get fingerprint => sha256
      .convert(
        base64.decode(
          certificate.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''),
        ),
      )
      .toString();

  Map<String, dynamic> toJson() => {
    'dnsName': dnsName,
    'certificate': certificate,
    if (effectiveCustomName != null) 'customName': effectiveCustomName,
    if (effectiveDeviceName != null) 'deviceName': effectiveDeviceName,
    if (displayName != null) 'displayName': displayName,
    if (lastHost != null) 'lastHost': lastHost,
    if (lastPort != null) 'lastPort': lastPort,
    if (lastSeen != null) 'lastSeen': lastSeen!.toIso8601String(),
  };
}

/// Call rememberVerified only after an authenticated, user-confirmed pairing.
class TrustedDeviceStore {
  TrustedDeviceStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  static const _key = 'elio_trusted_devices_v1';
  static Future<void> _queue = Future.value();

  Future<List<TrustedDevice>> _read() async {
    final text = await _storage.read(key: _key);
    if (text == null) return [];
    final dynamic decoded = jsonDecode(text);
    if (decoded is! List) {
      throw const FormatException('Trusted device store is corrupt');
    }
    final devices = <TrustedDevice>[];
    for (final dynamic item in decoded) {
      if (item is! Map ||
          item['dnsName'] is! String ||
          item['certificate'] is! String) {
        throw const FormatException('Trusted device store is corrupt');
      }
      final device = TrustedDevice(
        dnsName: item['dnsName'] as String,
        certificate: item['certificate'] as String,
        customName: item['customName'] as String?,
        deviceName: item['deviceName'] as String?,
        displayName: item['displayName'] as String?,
        lastHost: item['lastHost'] as String?,
        lastPort: item['lastPort'] is int
            ? item['lastPort'] as int
            : (item['lastPort'] is String
                ? int.tryParse(item['lastPort'] as String)
                : null),
        lastSeen: item['lastSeen'] is String
            ? DateTime.tryParse(item['lastSeen'] as String)
            : null,
      );
      if (devices.any((d) => d.dnsName == device.dnsName)) {
        throw const FormatException('Duplicate device identity');
      }
      devices.add(device);
    }
    return devices;
  }

  Future<List<TrustedDevice>> list() async {
    await _queue;
    return _read();
  }

  Future<void> _update(Future<void> Function() operation) {
    final result = _queue.then((_) => operation());
    _queue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace stack) {},
    );
    return result;
  }

  Future<void> rememberVerified(
    TrustedDevice peer, {
    required String verifiedFingerprint,
  }) => _update(() async {
    if (peer.fingerprint != verifiedFingerprint) {
      throw const FormatException('Peer fingerprint was not verified');
    }
    final devices = await _read();
    for (var i = 0; i < devices.length; i++) {
      final existing = devices[i];
      if (existing.dnsName == peer.dnsName) {
        if (existing.fingerprint != peer.fingerprint) {
          throw StateError(
            'Peer identity changed; remove trust before pairing again',
          );
        }
        devices[i] = existing.copyWith(
          customName: peer.customName ??
              (peer.displayName ?? existing.customName),
          deviceName: peer.deviceName ?? existing.deviceName,
          lastHost: peer.lastHost ?? existing.lastHost,
          lastPort: peer.lastPort ?? existing.lastPort,
          lastSeen: peer.lastSeen ?? existing.lastSeen,
        );
        await _storage.write(
          key: _key,
          value: jsonEncode(devices.map((d) => d.toJson()).toList()),
        );
        return;
      }
    }
    devices.add(peer);
    await _storage.write(
      key: _key,
      value: jsonEncode(devices.map((d) => d.toJson()).toList()),
    );
  });

  Future<void> updateEndpoint(
    String dnsName, {
    required String host,
    required int port,
  }) => _update(() async {
    final devices = await _read();
    var found = false;
    for (var i = 0; i < devices.length; i++) {
      if (devices[i].dnsName == dnsName) {
        devices[i] = devices[i].copyWith(
          lastHost: host,
          lastPort: port,
          lastSeen: DateTime.now(),
        );
        found = true;
        break;
      }
    }
    if (found) {
      await _storage.write(
        key: _key,
        value: jsonEncode(devices.map((d) => d.toJson()).toList()),
      );
    }
  });

  Future<void> updateCustomName(
    String dnsName,
    String? customName,
  ) => _update(() async {
    final devices = await _read();
    var found = false;
    for (var i = 0; i < devices.length; i++) {
      if (devices[i].dnsName == dnsName) {
        final trimmed = customName?.trim();
        devices[i] = devices[i].copyWith(
          customName: trimmed != null && trimmed.isNotEmpty ? trimmed : null,
          clearCustomName: trimmed == null || trimmed.isEmpty,
        );
        found = true;
        break;
      }
    }
    if (found) {
      await _storage.write(
        key: _key,
        value: jsonEncode(devices.map((d) => d.toJson()).toList()),
      );
    }
  });

  Future<void> updateDeviceName(
    String dnsName,
    String deviceName,
  ) => _update(() async {
    final trimmed = deviceName.trim();
    if (trimmed.isEmpty) return;
    final devices = await _read();
    var found = false;
    for (var i = 0; i < devices.length; i++) {
      if (devices[i].dnsName == dnsName) {
        devices[i] = devices[i].copyWith(deviceName: trimmed);
        found = true;
        break;
      }
    }
    if (found) {
      await _storage.write(
        key: _key,
        value: jsonEncode(devices.map((d) => d.toJson()).toList()),
      );
    }
  });

  Future<void> updateDisplayName(
    String dnsName,
    String displayName,
  ) => updateCustomName(
    dnsName,
    displayName.trim().isEmpty ? null : displayName.trim(),
  );

  Future<void> remove(String dnsName) => _update(() async {
    final devices = await _read();
    devices.removeWhere((device) => device.dnsName == dnsName);
    await _storage.write(
      key: _key,
      value: jsonEncode(devices.map((d) => d.toJson()).toList()),
    );
  });
}
