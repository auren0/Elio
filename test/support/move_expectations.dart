import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:elio/core/move/move_receipt.dart';

/// The send data matching [r], for tests about other parts of the Move flow.
SentMoveItem sentFor(VerifiedCopyReceipt r) => SentMoveItem(
  moveOpId: r.moveOpId,
  sourceUri: r.sourceUri,
  mediaId: r.sourceMediaId,
  name: r.sourceName,
  size: r.sourceSize,
  generation: r.sourceGeneration,
  sha256: r.destinationSha256,
);

String fixtureCertificate(String role) =>
    File('test/fixtures/tls/$role.pem').readAsStringSync();

/// Signs [receipt] with a public test-only fixture key.
VerifiedCopyReceipt signedBy(String role, VerifiedCopyReceipt receipt) {
  final key = CryptoUtils.rsaPrivateKeyFromPem(
    File('test/fixtures/tls/$role.key').readAsStringSync(),
  );
  return receipt.copyWith(
    signature: base64.encode(CryptoUtils.rsaSign(key, receipt.canonicalBytes)),
  );
}
