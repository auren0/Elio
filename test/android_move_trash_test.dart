import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:elio/core/move/android_move_foundation.dart';
import 'package:elio/core/move/android_move_gate.dart';
import 'package:elio/core/move/move_receipt.dart';
import 'package:elio/core/move/move_receipt_store.dart';
import 'package:elio/core/move/move_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/move_expectations.dart';

void main() {
  group('Android Move Phase 2 — MediaStore Trash Integration Tests', () {
    late Directory tempDir;
    late File storeFile;
    late File destFile;
    late String destHash;
    final testBytes = [101, 102, 103, 104];

    late AsymmetricKeyPair<dynamic, dynamic> keyPair;
    late RSAPrivateKey receiverPrivateKey;
    late RSAPublicKey receiverPublicKey;
    const receiverFingerprint = 'rec-fp-12345';
    const peerFingerprint = 'phone-fp-67890';

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elio_move_trash_test_');
      storeFile = File('${tempDir.path}/move_journal.json');
      destFile = File('${tempDir.path}/test_image.jpg');
      await destFile.writeAsBytes(testBytes);
      destHash = sha256.convert(testBytes).toString();

      keyPair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      receiverPrivateKey = keyPair.privateKey as RSAPrivateKey;
      receiverPublicKey = keyPair.publicKey as RSAPublicKey;

      // Ensure test gate is reset to false before each test
      AndroidMoveTestGate.setTestMode(false);
    });

    tearDown(() async {
      AndroidMoveTestGate.setTestMode(false);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    VerifiedCopyReceipt makeSignedReceipt({
      String opId = 'op-trash-1',
      String receiptId = 'rc-trash-1',
      String uri = 'content://media/external/images/media/101',
      int mediaId = 101,
      int generation = 5,
      int? size,
      String? hash,
      int? expires,
      MoveOperationType opType = MoveOperationType.move,
      String? recFp,
      String? peerFp,
    }) {
      return VerifiedCopyReceipt.createSigned(
        receiptId: receiptId,
        transferId: 'tx-batch-1',
        moveOpId: opId,
        peerFingerprint: peerFp ?? peerFingerprint,
        receiverFingerprint: recFp ?? receiverFingerprint,
        receiverPrivateKey: receiverPrivateKey,
        senderDeviceName: 'Pixel 8 Pro',
        sourceUri: uri,
        sourceMediaId: mediaId,
        sourceVolume: 'external',
        sourceGeneration: generation,
        sourceName: 'test_image.jpg',
        sourceSize: size ?? testBytes.length,
        destinationPath: destFile.path,
        verifiedBytes: size ?? testBytes.length,
        destinationSha256: hash ?? destHash,
        verifiedAt: DateTime.now().millisecondsSinceEpoch,
        operationType: opType,
        expiresAt: expires ?? (DateTime.now().millisecondsSinceEpoch + 3600000),
      );
    }

    test('1. Valid signed receipt: passes cryptographic verification and authorization', () async {
      final receipt = makeSignedReceipt();

      await expectLater(
        receipt.validateForDeletion(
          actualPeerFingerprint: peerFingerprint,
          actualReceiverFingerprint: receiverFingerprint,
          trustedReceiverPublicKey: receiverPublicKey,
          actualSourceUri: 'content://media/external/images/media/101',
          currentSourceGeneration: 5,
          requireSignature: true,
        ),
        completes,
      );
    });

    test('2. Invalid or forged receipt: tampering with canonical fields fails verification', () {
      final receipt = makeSignedReceipt();

      // Tampered source URI
      final tamperedUri = receipt.copyWith(sourceUri: 'content://media/external/images/media/999');
      expect(tamperedUri.verifySignature(trustedReceiverPublicKey: receiverPublicKey), isFalse);

      // Tampered hash
      final tamperedHash = receipt.copyWith(destinationSha256: '00000000000000000000000000000000');
      expect(tamperedHash.verifySignature(trustedReceiverPublicKey: receiverPublicKey), isFalse);

      // Tampered generation
      final tamperedGen = receipt.copyWith(sourceGeneration: 999);
      expect(tamperedGen.verifySignature(trustedReceiverPublicKey: receiverPublicKey), isFalse);
    });

    test('3. Wrong trusted device: signature verification fails against non-matching public key', () {
      final receipt = makeSignedReceipt();

      final otherPair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      final otherPublicKey = otherPair.publicKey as RSAPublicKey;

      expect(receipt.verifySignature(trustedReceiverPublicKey: otherPublicKey), isFalse);
    });

    test('4. Expired receipt: fails validateForDeletion', () async {
      final expiredReceipt = makeSignedReceipt(expires: 500);

      expect(
        () => expiredReceipt.validateForDeletion(
          actualPeerFingerprint: peerFingerprint,
          actualReceiverFingerprint: receiverFingerprint,
          trustedReceiverPublicKey: receiverPublicKey,
          actualSourceUri: 'content://media/external/images/media/101',
          currentSourceGeneration: 5,
          nowMs: 1000,
          requireSignature: true,
        ),
        throwsFormatException,
      );
    });

    test('5. Replay prevention: cannot authorize or re-record the same moveOpId twice', () async {
      final store = MoveReceiptStore(storageFile: storeFile);
      final r1 = makeSignedReceipt(opId: 'op-replay-test', receiptId: 'rc-1');

      await store.recordReceipt(r1);
      await store.authorizeDeletion('rc-1');

      // Attempting to authorize again throws FormatException
      expect(() => store.authorizeDeletion('rc-1'), throwsFormatException);

      // Attempting to record duplicate moveOpId throws FormatException
      final r2 = makeSignedReceipt(opId: 'op-replay-test', receiptId: 'rc-2');
      expect(() => store.recordReceipt(r2), throwsFormatException);
    });

    test('6. Source generation mismatch: aborts Move if item was modified after copy', () async {
      final backend = AndroidMoveDryRunBackend();
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final receipt = makeSignedReceipt(generation: 5);

      // Receipt validation fails if current generation differs
      expect(
        () => receipt.validateForDeletion(
          actualPeerFingerprint: peerFingerprint,
          actualReceiverFingerprint: receiverFingerprint,
          trustedReceiverPublicKey: receiverPublicKey,
          actualSourceUri: receipt.sourceUri,
          currentSourceGeneration: 6, // modified!
          requireSignature: true,
        ),
        throwsFormatException,
      );

      // Coordinator handles generation change detected by backend
      backend.currentSourceGeneration = 6;
      final state = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: peerFingerprint,
        actualReceiverFingerprint: receiverFingerprint,
        trustedReceiverPublicKey: receiverPublicKey,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(state, MoveState.sourceRetained);
    });

    test('7. Destination file changed after verification: blocks authorization and preserves source', () async {
      final store = MoveReceiptStore(storageFile: storeFile);
      final receipt = makeSignedReceipt();
      await store.recordReceipt(receipt);

      // Mutate destination file on disk
      await destFile.writeAsBytes([9, 9, 9, 9, 9]);

      // Re-verification fails
      expect(await store.reverifyDestination(receipt), isFalse);

      // Authorization throws StateError
      expect(() => store.authorizeDeletion(receipt.receiptId), throwsStateError);
    });

    test('8. Android system confirmation accepted: item marked dryRunSuccess / moved', () async {
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.success);
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final receipt = makeSignedReceipt();

      final state = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: peerFingerprint,
        actualReceiverFingerprint: receiverFingerprint,
        trustedReceiverPublicKey: receiverPublicKey,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(state, MoveState.dryRunSuccess);
      expect(store.entries[receipt.receiptId]!.isDryRun, isTrue);
      expect(store.entries[receipt.receiptId]!.isRealMoveCompleted, isFalse);
    });

    test('9. Android system confirmation denied: source preserved as sourceRetained', () async {
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.userDenied);
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final receipt = makeSignedReceipt();

      final state = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: peerFingerprint,
        actualReceiverFingerprint: receiverFingerprint,
        trustedReceiverPublicKey: receiverPublicKey,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(state, MoveState.sourceRetained);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.sourceRetained);
    });

    test('10. Trash outcome verified: queries MediaStore for IS_TRASHED flag', () async {
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.success);
      final status = await backend.queryItemStatus('content://media/external/images/media/101', 101);

      expect(status.outcome, AndroidMoveItemOutcome.trashed);
      expect(status.isTrashed, isTrue);
    });

    test('11. Trash outcome uncertain: reports uncertain and does not assume deletion', () async {
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.uncertain);
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final receipt = makeSignedReceipt();

      final state = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: peerFingerprint,
        actualReceiverFingerprint: receiverFingerprint,
        trustedReceiverPublicKey: receiverPublicKey,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(state, MoveState.uncertain);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.uncertain);
    });

    test('12. Partial batch execution: tracks per-item outcomes independently', () async {
      final backend = AndroidMoveDryRunBackend();
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      // Create files for 3 items
      final f2 = File('${tempDir.path}/item2.jpg')..writeAsBytesSync([1, 2]);
      final f3 = File('${tempDir.path}/item3.jpg')..writeAsBytesSync([3, 4]);

      final r1 = makeSignedReceipt(opId: 'b-1', receiptId: 'rc-b1', uri: 'content://media/1', mediaId: 1);
      final r2 = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-b2',
        transferId: 'batch-tx',
        moveOpId: 'b-2',
        peerFingerprint: peerFingerprint,
        receiverFingerprint: receiverFingerprint,
        receiverPrivateKey: receiverPrivateKey,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/2',
        sourceMediaId: 2,
        sourceVolume: 'external',
        sourceGeneration: 10,
        sourceName: 'item2.jpg',
        sourceSize: 2,
        destinationPath: f2.path,
        verifiedBytes: 2,
        destinationSha256: sha256.convert([1, 2]).toString(),
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );
      final r3 = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-b3',
        transferId: 'batch-tx',
        moveOpId: 'b-3',
        peerFingerprint: peerFingerprint,
        receiverFingerprint: receiverFingerprint,
        receiverPrivateKey: receiverPrivateKey,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/3',
        sourceMediaId: 3,
        sourceVolume: 'external',
        sourceGeneration: 20,
        sourceName: 'item3.jpg',
        sourceSize: 2,
        destinationPath: f3.path,
        verifiedBytes: 2,
        destinationSha256: sha256.convert([3, 4]).toString(),
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final batchResults = await coordinator.executeBatchMove(
        receipts: [r1, r2, r3],
        sentItems: [r1, r2, r3].map(sentFor).toList(),
        actualPeerFingerprint: peerFingerprint,
        actualReceiverFingerprint: receiverFingerprint,
        trustedReceiverPublicKey: receiverPublicKey,
        confirmBatchMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(batchResults.length, 3);
      expect(batchResults['rc-b1'], MoveState.dryRunSuccess);
      expect(batchResults['rc-b2'], MoveState.dryRunSuccess);
      expect(batchResults['rc-b3'], MoveState.dryRunSuccess);
    });

    test('13. Crash recovery reconciliation: verifies MediaStore status without repeating deletion', () async {
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.success);
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final receipt = makeSignedReceipt(opId: 'crash-op', receiptId: 'rc-crash');
      await store.recordReceipt(receipt);
      await store.authorizeDeletion(receipt.receiptId);
      await store.updateState(receipt.receiptId, MoveState.deletionRequested, isDryRun: true);

      // Simulate crash during deletionRequested: reconcile checks status directly
      final reconciledState = await coordinator.reconcileUnfinishedMove(
        receiptId: receipt.receiptId,
        isDryRun: true,
      );

      expect(reconciledState, MoveState.dryRunSuccess);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.dryRunSuccess);
    });

    test('14. Test gate enforcement: blocks real Move when test mode is disabled', () async {
      expect(AndroidMoveTestGate.isTestModeEnabled, isFalse);

      // Attempting real move when test mode is off throws StateError
      expect(
        () => AndroidMoveTestGate.assertMoveAllowed(isDryRun: false),
        throwsStateError,
      );

      // Dry run is always permitted regardless of test gate
      expect(() => AndroidMoveTestGate.assertMoveAllowed(isDryRun: true), returnsNormally);

      // Enabling test mode allows execution
      AndroidMoveTestGate.setTestMode(true);
      expect(AndroidMoveTestGate.isTestModeEnabled, isTrue);
      expect(() => AndroidMoveTestGate.assertMoveAllowed(isDryRun: false), returnsNormally);
    });

    test('15. DryRunBackend security: strictly rejects real deletion requests', () async {
      final backend = AndroidMoveDryRunBackend();
      final receipt = makeSignedReceipt();

      expect(
        () => backend.requestDeletion(item: sentFor(receipt), isDryRun: false),
        throwsStateError,
      );

      expect(
        () => backend.requestBatchDeletion(items: [sentFor(receipt)], isDryRun: false),
        throwsStateError,
      );
    });
  });
}
