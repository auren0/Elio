import 'package:elio/core/move/move_receipt.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_batch_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

const _hour = 3600 * 1000;

VerifiedCopyReceipt _receipt({required int verifiedAt, required int expiresAt}) =>
    VerifiedCopyReceipt(
      receiptId: 'r1',
      transferId: 't1',
      moveOpId: 'm1',
      peerFingerprint: 'peer',
      senderDeviceName: 'Phone',
      sourceUri: 'content://media/external/images/media/42',
      sourceMediaId: 42,
      sourceVolume: 'external',
      sourceGeneration: 5,
      sourceName: 'a.jpg',
      sourceSize: 1,
      destinationPath: 'C:/x/a.jpg',
      verifiedBytes: 1,
      destinationSha256: 'a' * 64,
      verifiedAt: verifiedAt,
      operationType: MoveOperationType.move,
      expiresAt: expiresAt,
    );

Future<void> _validate(VerifiedCopyReceipt r) => r.validateForDeletion(
  actualPeerFingerprint: 'peer',
  actualSourceUri: 'content://media/external/images/media/42',
  currentSourceGeneration: 5,
);

void main() {
  group('Move receipt: lifetime counted on the phone monotonic clock', () {
    test('PC clock an hour behind or ahead of the phone: still valid', () async {
      final phoneWall = DateTime.now().millisecondsSinceEpoch;
      for (final pcOffset in [-_hour, _hour]) {
        final signedAt = phoneWall + pcOffset;
        final receipt = _receipt(verifiedAt: signedAt, expiresAt: signedAt + _hour)
          ..markReceived(elapsed: () => const Duration(minutes: 30));
        await _validate(receipt);
      }
    });

    test('held longer than its signed lifetime: rejected whatever the wall clock says', () async {
      // A wall-clock reading far in the future would have passed the old check.
      final wall = DateTime.now().millisecondsSinceEpoch;
      final receipt = _receipt(verifiedAt: wall, expiresAt: wall + _hour)
        ..markReceived(elapsed: () => const Duration(minutes: 61));
      await expectLater(_validate(receipt), throwsA(isA<MoveReceiptRejected>()));
    });

    test('a lifetime above the 60 minute maximum or non-positive is refused', () async {
      final wall = DateTime.now().millisecondsSinceEpoch;
      for (final lifetime in [2 * _hour, 0, -1]) {
        final receipt = _receipt(verifiedAt: wall, expiresAt: wall + lifetime)
          ..markReceived(elapsed: () => Duration.zero);
        await expectLater(_validate(receipt), throwsA(isA<MoveReceiptRejected>()));
      }
    });
  });

  group('batch approval: window counted on a monotonic clock', () {
    CompanionBatchApproval approval(int approvedAt, Duration Function() elapsed) {
      final session = newCompanionId();
      final item = CompanionItem(
        sessionId: session,
        itemId: newCompanionId(),
        uri: 'content://media/external/images/media/1',
        volume: 'external',
        mediaId: 1,
        generation: 1,
        storeVersion: 'v',
        name: 'a.jpg',
        mimeType: 'image/jpeg',
        size: 1,
        androidApi: 30,
        sha256: '1' * 64,
        expiresAt: approvedAt + 600000,
      );
      return CompanionBatchApproval(
        manifest: CompanionBatchManifest(
          batchId: 'b',
          sessionId: session,
          items: [item],
          createdAt: approvedAt,
        ),
        destinationPath: 'd',
        approvedAt: approvedAt,
        peerSha256: 'p',
        elapsed: elapsed,
      );
    }

    test('wall-clock timestamps hours off do not matter; elapsed time does', () {
      final wall = DateTime.now().millisecondsSinceEpoch;
      for (final stamp in [wall - 2 * _hour, wall + 2 * _hour]) {
        final a = approval(stamp, () => const Duration(minutes: 59));
        a.verifyNextItem(a.manifest.items.first, actualPeerSha256: 'p', actualDestination: 'd');
        final late = approval(stamp, () => const Duration(minutes: 61));
        expect(
          () => late.verifyNextItem(late.manifest.items.first, actualPeerSha256: 'p', actualDestination: 'd'),
          throwsFormatException,
        );
      }
    });
  });
}
