import 'dart:io';

import 'package:flutter/services.dart';

import 'trusted_devices.dart';

class DeviceNameService {
  static const MethodChannel _defaultAndroidChannel =
      MethodChannel('elio/android_companion');

  /// Sanitizes an untrusted or system-provided device name for safe UI display.
  /// Strips control characters, non-printable characters, and limits length to 64.
  static String sanitize(String? raw) {
    if (raw == null) return '';
    final cleaned = raw.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
    if (cleaned.length > 64) {
      return cleaned.substring(0, 64).trim();
    }
    return cleaned;
  }

  /// Discovers the local device name from the operating system without
  /// requesting unnecessary permissions or hardcoding values.
  static Future<String> getLocalDeviceName({
    MethodChannel? channelOverride,
  }) async {
    if (Platform.isWindows) {
      final env = Platform.environment['COMPUTERNAME']?.trim();
      if (env != null && env.isNotEmpty) {
        final sanitized = sanitize(env);
        if (sanitized.isNotEmpty) return sanitized;
      }
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) {
        final sanitized = sanitize(host);
        if (sanitized.isNotEmpty) return sanitized;
      }
      return 'Windows PC';
    } else if (Platform.isAndroid) {
      final channel = channelOverride ?? _defaultAndroidChannel;
      try {
        final result = await channel.invokeMethod<String>('getDeviceName');
        final sanitized = sanitize(result);
        if (sanitized.isNotEmpty) return sanitized;
      } catch (_) {}
      return 'Android Phone';
    } else if (Platform.isMacOS) {
      final host = Platform.localHostname.trim();
      return host.isNotEmpty ? sanitize(host) : 'Mac';
    } else if (Platform.isLinux) {
      final host = Platform.localHostname.trim();
      return host.isNotEmpty ? sanitize(host) : 'Linux PC';
    }
    final host = Platform.localHostname.trim();
    return host.isNotEmpty ? sanitize(host) : 'Device';
  }

  /// Formats a peer's label according to display priority:
  /// 1. User-defined custom nickname
  /// 2. Authenticated device-provided name
  /// 3. Safe platform/model fallback
  /// 4. Shortened stable device identifier
  ///
  /// If [allPeers] contains other devices with the identical base display name,
  /// a shortened stable identifier is appended to disambiguate duplicates.
  static String formatPeerLabel(
    TrustedDevice entry,
    List<TrustedDevice> allPeers, {
    String? platformFallback,
    bool includeEndpoint = false,
  }) {
    final baseName = entry.displayNameWithFallback(
      platformFallback: platformFallback,
    );
    final isDuplicate = allPeers
        .where(
          (p) =>
              p.dnsName != entry.dnsName &&
              p.displayNameWithFallback(platformFallback: platformFallback) ==
                  baseName,
        )
        .isNotEmpty;

    final uniqueName = isDuplicate
        ? '$baseName (${entry.dnsName.substring(5, 13)})'
        : baseName;

    if (includeEndpoint && entry.lastHost != null) {
      final port = entry.lastPort ?? 49329;
      return '$uniqueName • ${entry.lastHost}:$port';
    }
    return uniqueName;
  }
}
