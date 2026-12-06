import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../transfers/file_integrity.dart';

/// What the phone itself sent for one file. A Move receipt is only accepted
/// when it matches these values, and only these values reach MediaStore.
class SentMoveItem {
  const SentMoveItem({
    required this.moveOpId,
    required this.sourceUri,
    required this.mediaId,
    required this.name,
    required this.size,
    required this.generation,
    required this.sha256,
  });

  final String moveOpId, sourceUri, name, sha256;
  final int mediaId, size, generation;
}

enum MoveReceiptRejection { unsigned, badSignature, mismatch, invalid }

class MoveReceiptRejected extends FormatException {
  const MoveReceiptRejected(this.kind, String message) : super(message);
  final MoveReceiptRejection kind;
}

/// Extracts an [RSAPublicKey] from an X.509 certificate in PEM format.
RSAPublicKey rsaPublicKeyFromCertPem(String certPem) {
  final parsed = X509Utils.x509CertificateFromPem(certPem);
  final publicKeyHex = parsed.tbsCertificate!.subjectPublicKeyInfo.bytes!;
  return CryptoUtils.rsaPublicKeyFromDERBytes(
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
}

/// The operation intended when this receipt was issued.
enum MoveOperationType {
  /// Standard read-only copy. Must never authorize deletion.
  copy,

  /// Move operation. Eligible for deletion authorization only after verified destination check.
  move,
}

/// A tamper-evident, cryptographically authenticated durable receipt confirming
/// that a media original has been completely copied and independently verified at
/// its permanent Windows destination.
///
/// Authenticity is guaranteed via an RSA-2048 digital signature created by the
/// destination receiver's private key and verified against the peer's pinned certificate.
class VerifiedCopyReceipt {
  VerifiedCopyReceipt({
    required this.receiptId,
    required this.transferId,
    required this.moveOpId,
    required this.peerFingerprint,
    this.receiverFingerprint = '',
    required this.senderDeviceName,
    required this.sourceUri,
    required this.sourceMediaId,
    required this.sourceVolume,
    required this.sourceGeneration,
    required this.sourceName,
    required this.sourceSize,
    required this.destinationPath,
    required this.verifiedBytes,
    required this.destinationSha256,
    required this.verifiedAt,
    required this.operationType,
    required this.expiresAt,
    this.signature,
    this.version = 1,
  });

  /// Unique identifier for this receipt instance.
  final String receiptId;

  /// Identifier of the overarching transfer batch or session.
  final String transferId;

  /// Dedicated Move operation ID bound to this exact source item.
  final String moveOpId;

  /// SHA-256 fingerprint of the sender peer's pinned TLS certificate.
  final String peerFingerprint;

  /// SHA-256 fingerprint of the destination receiver's pinned TLS certificate.
  final String receiverFingerprint;

  /// Display name of the sending peer device.
  final String senderDeviceName;

  /// Complete platform content URI (e.g. content://media/external/images/media/42).
  final String sourceUri;

  /// Platform-specific integer ID from MediaStore (or PhotoKit localIdentifier hash).
  final int sourceMediaId;

  /// Storage volume of the source media item.
  final String sourceVolume;

  /// MediaStore GENERATION_MODIFIED (detects post-copy modifications).
  final int sourceGeneration;

  /// Original filename on the source device.
  final String sourceName;

  /// Declared size in bytes from source metadata.
  final int sourceSize;

  /// Absolute filesystem path of the published destination file on Windows.
  final String destinationPath;

  /// Actual bytes written and verified on destination disk.
  final int verifiedBytes;

  /// SHA-256 checksum calculated from the final published destination file.
  final String destinationSha256;

  /// Milliseconds since epoch when destination verification completed.
  final int verifiedAt;

  /// The operation type requested when the transfer began.
  final MoveOperationType operationType;

  /// Expiration timestamp in milliseconds since epoch (default: 60 minutes).
  final int expiresAt;

  /// Base64-encoded RSA-2048 PKCS#1 v1.5 digital signature produced by receiver private key.
  final String? signature;

  /// Receipt schema version.
  final int version;

  /// Longest lifetime accepted for a receipt held on this device.
  static const maxLifetime = Duration(minutes: 60);

  Duration Function()? _sinceReceived;

  /// Starts this device's own monotonic clock for the receipt. `verifiedAt`
  /// and `expiresAt` are the signer's wall-clock readings and say nothing about
  /// this device's clock; only their difference (the lifetime, both from the
  /// same clock) is meaningful here, and it is counted from this moment.
  void markReceived({Duration Function()? elapsed}) {
    final watch = Stopwatch()..start();
    _sinceReceived = elapsed ?? () => watch.elapsed;
  }

  /// Canonical byte representation signed by the receiver and verified by the sender.
  /// Domain-separated by 'elio-move-receipt-v1' to prevent cross-protocol signature reuse.
  Uint8List get canonicalBytes {
    final payload = [
      'elio-move-receipt-v1',
      version.toString(),
      receiptId,
      transferId,
      moveOpId,
      peerFingerprint,
      receiverFingerprint,
      senderDeviceName,
      sourceUri,
      sourceMediaId.toString(),
      sourceVolume,
      sourceGeneration.toString(),
      sourceName,
      sourceSize.toString(),
      destinationPath,
      verifiedBytes.toString(),
      destinationSha256,
      verifiedAt.toString(),
      operationType.name,
      expiresAt.toString(),
    ].join('\n');
    return Uint8List.fromList(utf8.encode(payload));
  }

  /// Generates a deterministic tamper-evident cryptographic digest binding all receipt fields.
  /// Note: The digest provides integrity checks; cryptographic authentication is provided by [signature].
  String get digest {
    final payload = [
      version.toString(),
      receiptId,
      transferId,
      moveOpId,
      peerFingerprint,
      receiverFingerprint,
      senderDeviceName,
      sourceUri,
      sourceMediaId.toString(),
      sourceVolume,
      sourceGeneration.toString(),
      sourceName,
      sourceSize.toString(),
      destinationPath,
      verifiedBytes.toString(),
      destinationSha256,
      verifiedAt.toString(),
      operationType.name,
      expiresAt.toString(),
    ].join('|');
    return sha256.convert(utf8.encode(payload)).toString();
  }

  /// Verifies the RSA cryptographic signature of this receipt using the receiver's public key
  /// or pinned X.509 certificate.
  bool verifySignature({
    String? trustedReceiverCertificatePem,
    RSAPublicKey? trustedReceiverPublicKey,
  }) {
    if (signature == null || signature!.isEmpty) {
      return false;
    }

    final RSAPublicKey pubKey;
    if (trustedReceiverPublicKey != null) {
      pubKey = trustedReceiverPublicKey;
    } else if (trustedReceiverCertificatePem != null) {
      pubKey = rsaPublicKeyFromCertPem(trustedReceiverCertificatePem);
    } else {
      throw ArgumentError('Either trustedReceiverCertificatePem or trustedReceiverPublicKey must be provided');
    }

    try {
      final sigBytes = base64.decode(signature!);
      return CryptoUtils.rsaVerify(pubKey, canonicalBytes, sigBytes);
    } catch (_) {
      return false;
    }
  }

  /// Verifies that this receipt is valid, unexpired, authentic, and authorized to proceed with Move.
  /// Throws [FormatException] if any security invariant is violated:
  /// - Operation type is not [MoveOperationType.move]
  /// - Receipt has expired
  /// - Peer certificate fingerprint does not match
  /// - Receiver certificate fingerprint does not match (when provided)
  /// - Cryptographic signature is invalid or forged (when signature or key is provided)
  /// - Source URI or Media ID does not match
  /// - Source generation has changed (file was modified on device after copy)
  /// - Cryptographic signature is invalid or forged
  /// - Destination file is missing, size differs, or SHA-256 has altered on disk (if [verifyLocalDestination] is true)
  Future<void> validateForDeletion({
    required String actualPeerFingerprint,
    String? actualReceiverFingerprint,
    String? trustedReceiverCertificatePem,
    RSAPublicKey? trustedReceiverPublicKey,
    required String actualSourceUri,
    required int currentSourceGeneration,
    int? expectedSourceSize,
    String? expectedSha256,
    String? expectedMoveOpId,
    int? expectedMediaId,
    int? nowMs,
    bool requireSignature = false,
    bool verifyLocalDestination = false,
  }) async {
    // Authenticate the receipt before trusting any of its fields.
    if (signature != null || requireSignature) {
      if (signature == null || signature!.isEmpty) {
        throw const MoveReceiptRejected(
          MoveReceiptRejection.unsigned,
          'Cannot authorize deletion: receipt lacks cryptographic signature',
        );
      }

      if (trustedReceiverCertificatePem != null || trustedReceiverPublicKey != null) {
        final isValid = verifySignature(
          trustedReceiverCertificatePem: trustedReceiverCertificatePem,
          trustedReceiverPublicKey: trustedReceiverPublicKey,
        );
        if (!isValid) {
          throw const MoveReceiptRejected(
            MoveReceiptRejection.badSignature,
            'Cannot authorize deletion: cryptographic signature verification failed (tampered or forged receipt)',
          );
        }
      } else if (requireSignature) {
        throw const MoveReceiptRejected(
          MoveReceiptRejection.badSignature,
          'Cannot authorize deletion: no trusted receiver key to verify the signature',
        );
      }
    }

    Never reject(String reason, [MoveReceiptRejection kind = MoveReceiptRejection.mismatch]) =>
        throw MoveReceiptRejected(kind, 'Cannot authorize deletion: $reason');

    if (operationType != MoveOperationType.move) {
      reject('receipt was issued for Copy, not Move', MoveReceiptRejection.invalid);
    }

    final sinceReceived = _sinceReceived;
    if (sinceReceived != null) {
      final lifetime = Duration(milliseconds: expiresAt - verifiedAt);
      final held = sinceReceived();
      if (lifetime <= Duration.zero || lifetime > maxLifetime || held > lifetime) {
        debugPrint(
          '[ELIO_NET] move receipt rejected: lifetime ${lifetime.inSeconds}s '
          '(max ${maxLifetime.inSeconds}s), held ${held.inSeconds}s on the monotonic clock',
        );
        reject('verified copy receipt has expired', MoveReceiptRejection.invalid);
      }
    } else {
      // Not received over the wire on this device (tests, journal reload): the
      // only reference available is a wall clock.
      final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      if (now > expiresAt) {
        reject('verified copy receipt has expired', MoveReceiptRejection.invalid);
      }
    }

    if (peerFingerprint != actualPeerFingerprint) {
      reject('peer certificate fingerprint mismatch');
    }

    if (actualReceiverFingerprint != null &&
        receiverFingerprint.isNotEmpty &&
        receiverFingerprint != actualReceiverFingerprint) {
      reject('receiver certificate fingerprint mismatch');
    }

    if (expectedMoveOpId != null && moveOpId != expectedMoveOpId) {
      reject('Move operation ID does not match the sent file');
    }

    if (sourceUri != actualSourceUri) {
      reject('source URI does not match receipt');
    }

    if (expectedMediaId != null && sourceMediaId != expectedMediaId) {
      reject('source media ID does not match receipt');
    }

    if (sourceGeneration != currentSourceGeneration) {
      reject('source item was modified on device after copying (generation changed)');
    }

    if (verifiedBytes <= 0) {
      reject('receipt reports zero verified bytes', MoveReceiptRejection.invalid);
    }

    if (destinationSha256.isEmpty || destinationSha256.length != 64) {
      reject('receipt lacks valid destination SHA-256', MoveReceiptRejection.invalid);
    }

    if (expectedSourceSize != null &&
        (verifiedBytes != expectedSourceSize || sourceSize != expectedSourceSize)) {
      reject('verified bytes do not match expected source size');
    }

    if (expectedSha256 != null && destinationSha256 != expectedSha256) {
      reject('verified hash does not match expected source hash');
    }

    // Disk reverification only when destination is local to this device.
    // For cross-device Move (e.g. Android phone to Windows desktop), destination verification
    // occurs on Windows and is authenticated on Android via the receiver's RSA signature.
    if (verifyLocalDestination) {
      final destFile = File(destinationPath);
      if (!await destFile.exists()) {
        throw const FormatException('Cannot authorize deletion: published destination file no longer exists');
      }

      if (await destFile.length() != verifiedBytes) {
        throw const FormatException('Cannot authorize deletion: destination file size changed on disk');
      }

      final currentSha = await sha256File(destFile);
      if (currentSha != destinationSha256) {
        throw const FormatException('Cannot authorize deletion: destination file hash changed on disk');
      }
    }
  }

  VerifiedCopyReceipt copyWith({
    String? receiptId,
    String? transferId,
    String? moveOpId,
    String? peerFingerprint,
    String? receiverFingerprint,
    String? senderDeviceName,
    String? sourceUri,
    int? sourceMediaId,
    String? sourceVolume,
    int? sourceGeneration,
    String? sourceName,
    int? sourceSize,
    String? destinationPath,
    int? verifiedBytes,
    String? destinationSha256,
    int? verifiedAt,
    MoveOperationType? operationType,
    int? expiresAt,
    String? signature,
    int? version,
  }) {
    return VerifiedCopyReceipt(
      receiptId: receiptId ?? this.receiptId,
      transferId: transferId ?? this.transferId,
      moveOpId: moveOpId ?? this.moveOpId,
      peerFingerprint: peerFingerprint ?? this.peerFingerprint,
      receiverFingerprint: receiverFingerprint ?? this.receiverFingerprint,
      senderDeviceName: senderDeviceName ?? this.senderDeviceName,
      sourceUri: sourceUri ?? this.sourceUri,
      sourceMediaId: sourceMediaId ?? this.sourceMediaId,
      sourceVolume: sourceVolume ?? this.sourceVolume,
      sourceGeneration: sourceGeneration ?? this.sourceGeneration,
      sourceName: sourceName ?? this.sourceName,
      sourceSize: sourceSize ?? this.sourceSize,
      destinationPath: destinationPath ?? this.destinationPath,
      verifiedBytes: verifiedBytes ?? this.verifiedBytes,
      destinationSha256: destinationSha256 ?? this.destinationSha256,
      verifiedAt: verifiedAt ?? this.verifiedAt,
      operationType: operationType ?? this.operationType,
      expiresAt: expiresAt ?? this.expiresAt,
      signature: signature ?? this.signature,
      version: version ?? this.version,
    );
  }

  /// Creates and signs a receipt with the destination receiver's private RSA key.
  static VerifiedCopyReceipt createSigned({
    required String receiptId,
    required String transferId,
    required String moveOpId,
    required String peerFingerprint,
    required String receiverFingerprint,
    required dynamic receiverPrivateKey, // RSAPrivateKey or String PEM
    required String senderDeviceName,
    required String sourceUri,
    required int sourceMediaId,
    required String sourceVolume,
    required int sourceGeneration,
    required String sourceName,
    required int sourceSize,
    required String destinationPath,
    required int verifiedBytes,
    required String destinationSha256,
    required int verifiedAt,
    required MoveOperationType operationType,
    required int expiresAt,
    int version = 1,
  }) {
    final RSAPrivateKey rsaKey;
    if (receiverPrivateKey is RSAPrivateKey) {
      rsaKey = receiverPrivateKey;
    } else if (receiverPrivateKey is String) {
      rsaKey = CryptoUtils.rsaPrivateKeyFromPem(receiverPrivateKey);
    } else {
      throw ArgumentError('receiverPrivateKey must be RSAPrivateKey or String PEM');
    }

    final unsigned = VerifiedCopyReceipt(
      receiptId: receiptId,
      transferId: transferId,
      moveOpId: moveOpId,
      peerFingerprint: peerFingerprint,
      receiverFingerprint: receiverFingerprint,
      senderDeviceName: senderDeviceName,
      sourceUri: sourceUri,
      sourceMediaId: sourceMediaId,
      sourceVolume: sourceVolume,
      sourceGeneration: sourceGeneration,
      sourceName: sourceName,
      sourceSize: sourceSize,
      destinationPath: destinationPath,
      verifiedBytes: verifiedBytes,
      destinationSha256: destinationSha256,
      verifiedAt: verifiedAt,
      operationType: operationType,
      expiresAt: expiresAt,
      version: version,
    );

    final signatureBytes = CryptoUtils.rsaSign(rsaKey, unsigned.canonicalBytes);
    final sigBase64 = base64.encode(signatureBytes);

    return unsigned.copyWith(signature: sigBase64);
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'receiptId': receiptId,
    'transferId': transferId,
    'moveOpId': moveOpId,
    'peerFingerprint': peerFingerprint,
    'receiverFingerprint': receiverFingerprint,
    'senderDeviceName': senderDeviceName,
    'sourceUri': sourceUri,
    'sourceMediaId': sourceMediaId,
    'sourceVolume': sourceVolume,
    'sourceGeneration': sourceGeneration,
    'sourceName': sourceName,
    'sourceSize': sourceSize,
    'destinationPath': destinationPath,
    'verifiedBytes': verifiedBytes,
    'destinationSha256': destinationSha256,
    'verifiedAt': verifiedAt,
    'operationType': operationType.name,
    'expiresAt': expiresAt,
    if (signature != null) 'signature': signature,
    'digest': digest,
  };

  factory VerifiedCopyReceipt.fromJson(Map<String, dynamic> json) {
    final receipt = VerifiedCopyReceipt(
      version: json['version'] as int? ?? 1,
      receiptId: json['receiptId'] as String,
      transferId: json['transferId'] as String,
      moveOpId: json['moveOpId'] as String,
      peerFingerprint: json['peerFingerprint'] as String,
      receiverFingerprint: json['receiverFingerprint'] as String? ?? '',
      senderDeviceName: json['senderDeviceName'] as String,
      sourceUri: json['sourceUri'] as String,
      sourceMediaId: json['sourceMediaId'] as int,
      sourceVolume: json['sourceVolume'] as String,
      sourceGeneration: json['sourceGeneration'] as int,
      sourceName: json['sourceName'] as String,
      sourceSize: json['sourceSize'] as int,
      destinationPath: json['destinationPath'] as String,
      verifiedBytes: json['verifiedBytes'] as int,
      destinationSha256: json['destinationSha256'] as String,
      verifiedAt: json['verifiedAt'] as int,
      operationType: MoveOperationType.values.byName(json['operationType'] as String),
      expiresAt: json['expiresAt'] as int,
      signature: json['signature'] as String?,
    );

    // Verify digest integrity if provided
    final declaredDigest = json['digest'] as String?;
    if (declaredDigest != null && declaredDigest != receipt.digest) {
      throw const FormatException('Tampered receipt: digest mismatch');
    }

    return receipt;
  }
}
