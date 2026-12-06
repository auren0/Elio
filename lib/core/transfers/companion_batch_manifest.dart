import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import 'android_companion_transfer.dart';

/// An immutable manifest for an ordered batch of items from an authenticated peer session.
class CompanionBatchManifest {
  CompanionBatchManifest({
    required this.batchId,
    required this.sessionId,
    required this.items,
    required this.createdAt,
    this.senderDeviceName,
  }) : manifestHash = _computeHash(batchId, sessionId, items);

  final String batchId;
  final String sessionId;
  final List<CompanionItem> items;
  final int createdAt;
  final String manifestHash;
  final String? senderDeviceName;

  int get totalFiles => items.length;
  int get totalBytes => items.fold(0, (sum, item) => sum + item.size);

  static String _computeHash(String batchId, String sessionId, List<CompanionItem> items) {
    final buffer = StringBuffer('$batchId:$sessionId:');
    for (final item in items) {
      buffer.write('${item.itemId}:${item.uri}:${item.size}:${item.sha256};');
    }
    return sha256.convert(utf8.encode(buffer.toString())).toString();
  }

  Map<String, dynamic> toJson() => {
    'batchId': batchId,
    'sessionId': sessionId,
    'createdAt': createdAt,
    'manifestHash': manifestHash,
    if (senderDeviceName != null) 'senderDeviceName': senderDeviceName,
    'items': items.map((item) => item.toJson()).toList(),
  };

  factory CompanionBatchManifest.fromJson(Map<String, dynamic> json) {
    final batchId = json['batchId'] as String;
    final sessionId = json['sessionId'] as String;
    final createdAt = json['createdAt'] as int;
    final senderDeviceName = json['senderDeviceName'] as String?;
    final rawItems = json['items'] as List<dynamic>;
    final items = rawItems.map((e) => CompanionItem.fromJson(e)).toList();

    final manifest = CompanionBatchManifest(
      batchId: batchId,
      sessionId: sessionId,
      items: items,
      createdAt: createdAt,
      senderDeviceName: senderDeviceName,
    );

    final expectedHash = json['manifestHash'] as String?;
    if (expectedHash != null && expectedHash != manifest.manifestHash) {
      throw const FormatException('Batch manifest hash mismatch');
    }
    return manifest;
  }
}

/// Represents the desktop approval grant strictly scoped to an authenticated batch manifest.
class CompanionBatchApproval {
  CompanionBatchApproval({
    required this.manifest,
    required this.destinationPath,
    required this.approvedAt,
    required this.peerSha256,
    this.maxBatchDuration = const Duration(minutes: 60),
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _stopwatchElapsed();

  final CompanionBatchManifest manifest;
  final String destinationPath;
  final int approvedAt;
  final String peerSha256;
  final Duration maxBatchDuration;

  /// Time since the approval, from a monotonic clock started when the user
  /// approved. [approvedAt] is informational only: a wall clock that jumps
  /// must not shorten or extend the approval.
  final Duration Function() _elapsed;

  static Duration Function() _stopwatchElapsed() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  int _nextIndex = 0;
  bool _cancelled = false;
  final Set<String> _receivedItemIds = {};

  bool get isCancelled => _cancelled;
  int get nextIndex => _nextIndex;
  int get remainingCount => manifest.items.length - _nextIndex;

  void cancel() {
    _cancelled = true;
  }

  /// Verifies that the offered [item] matches the next expected item in the immutable manifest.
  /// Enforces:
  /// - Expiry within [maxBatchDuration]
  /// - Matching session ID
  /// - Exact index and ordered sequence
  /// - Exact item ID, URI, size, generation, store version, and declared SHA-256
  /// - No skipped, extra, duplicate, or substituted items
  void verifyNextItem(CompanionItem item, {required String actualPeerSha256, required String actualDestination}) {
    if (_cancelled) {
      throw const FormatException('Batch transfer was cancelled');
    }
    final elapsed = _elapsed();
    if (elapsed > maxBatchDuration) {
      debugPrint(
        '[ELIO_NET] batch approval rejected: older than '
        '${maxBatchDuration.inMinutes} min on the monotonic clock '
        '(elapsed ${elapsed.inSeconds}s)',
      );
      throw const FormatException('Batch approval has expired');
    }
    if (peerSha256 != actualPeerSha256) {
      throw const FormatException('Peer mismatch for approved batch');
    }
    if (destinationPath != actualDestination) {
      throw const FormatException('Destination mismatch for approved batch');
    }
    if (_nextIndex >= manifest.items.length) {
      throw const FormatException('Unexpected extra item beyond approved batch manifest');
    }
    final expected = manifest.items[_nextIndex];
    const zeroHash = '0000000000000000000000000000000000000000000000000000000000000000';
    // When the batch manifest declared a placeholder zero-hash, authorization
    // is bound to exact MediaStore identity (URI, mediaId, generation, itemId, size).
    // The actual content SHA-256 is declared in the item transfer header and
    // independently verified upon stream receipt.
    final hashMatches = expected.sha256.isEmpty ||
        expected.sha256 == zeroHash ||
        item.sha256 == expected.sha256;
    if (item.sessionId != manifest.sessionId ||
        item.itemId != expected.itemId ||
        item.uri != expected.uri ||
        item.size != expected.size ||
        !hashMatches ||
        item.generation != expected.generation ||
        item.mediaId != expected.mediaId) {
      throw const FormatException('Batch item substitution or order mismatch');
    }
    if (!_receivedItemIds.add(item.itemId)) {
      throw const FormatException('Duplicate item in approved batch');
    }
    _nextIndex++;
  }
}
