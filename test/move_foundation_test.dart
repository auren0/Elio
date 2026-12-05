import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:elio/core/move/android_move_foundation.dart';
import 'package:elio/core/move/ios_move_foundation.dart';
import 'package:elio/core/move/move_asset.dart';
import 'package:elio/core/move/move_receipt.dart';
import 'package:elio/core/move/move_receipt_store.dart';
import 'package:elio/core/move/move_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/move_expectations.dart';

void main() {
  group('MoveStateMachine Tests', () {
    test('enforces linear forward progression through verified states', () {
      final machine = MoveStateMachine(initial: MoveState.selected);
      expect(machine.current, MoveState.selected);

      machine.transition(MoveState.copying);
      expect(machine.current, MoveState.copying);

      machine.transition(MoveState.copied);
      expect(machine.current, MoveState.copied);

      machine.transition(MoveState.verified);
      expect(machine.current, MoveState.verified);

      machine.transition(MoveState.deletionPending);
      expect(machine.current, MoveState.deletionPending);

      machine.transition(MoveState.deletionAuthorized);
      expect(machine.current, MoveState.deletionAuthorized);

      machine.transition(MoveState.deletionRequested);
      expect(machine.current, MoveState.deletionRequested);

      machine.transition(MoveState.moved);
      expect(machine.current, MoveState.moved);
      expect(machine.isTerminal, isTrue);

      expect(machine.history.length, 8);
    });

    test('Invariant 1: prevents jumping directly to deletion without verification', () {
      final machine = MoveStateMachine(initial: MoveState.selected);
      expect(() => machine.transition(MoveState.deletionPending), throwsStateError);
      expect(() => machine.transition(MoveState.deletionAuthorized), throwsStateError);
      expect(() => machine.transition(MoveState.deletionRequested), throwsStateError);
      expect(() => machine.transition(MoveState.moved), throwsStateError);
      expect(() => machine.transition(MoveState.dryRunSuccess), throwsStateError);
    });

    test('Invariant 8 & 9: user cancellation or denial transitions to sourceRetained', () {
      final machine = MoveStateMachine(initial: MoveState.deletionPending);
      machine.transition(MoveState.sourceRetained, reason: 'User cancelled');
      expect(machine.current, MoveState.sourceRetained);
      expect(machine.isTerminal, isTrue);

      // Terminal state cannot transition anywhere
      expect(() => machine.transition(MoveState.moved), throwsStateError);
      expect(() => machine.transition(MoveState.dryRunSuccess), throwsStateError);
    });

    test('Dry-run isolation: prevents transition to moved when isDryRun is true', () {
      final machine = MoveStateMachine(initial: MoveState.deletionRequested);

      // Attempting to mark 'moved' in dry run throws StateError
      expect(
        () => machine.transition(MoveState.moved, isDryRun: true),
        throwsStateError,
      );

      // Transition to dryRunSuccess in dry-run mode succeeds
      machine.transition(MoveState.dryRunSuccess, isDryRun: true);
      expect(machine.current, MoveState.dryRunSuccess);
      expect(machine.isTerminal, isTrue);
    });

    test('Dry-run isolation: prevents transition to dryRunSuccess when isDryRun is false', () {
      final machine = MoveStateMachine(initial: MoveState.deletionRequested);

      // Attempting to mark 'dryRunSuccess' in real run throws StateError
      expect(
        () => machine.transition(MoveState.dryRunSuccess, isDryRun: false),
        throwsStateError,
      );

      // Transition to moved in real run succeeds
      machine.transition(MoveState.moved, isDryRun: false);
      expect(machine.current, MoveState.moved);
      expect(machine.isTerminal, isTrue);
    });

    test('serializes and restores state history accurately', () {
      final machine = MoveStateMachine(initial: MoveState.selected);
      machine.transition(MoveState.copying);
      machine.transition(MoveState.copied);

      final json = machine.toJson();
      final restored = MoveStateMachine.fromJson(json);

      expect(restored.current, MoveState.copied);
      expect(restored.history.length, 3);
      expect(restored.history[1].to, MoveState.copying);
      expect(restored.history[2].to, MoveState.copied);
    });
  });

  group('VerifiedCopyReceipt Tests', () {
    late Directory tempDir;
    late File destFile;
    final testBytes = [10, 20, 30, 40, 50];
    late String testHash;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elio_receipt_test_');
      destFile = File('${tempDir.path}/verified_copy.jpg');
      await destFile.writeAsBytes(testBytes);
      testHash = sha256.convert(testBytes).toString();
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    VerifiedCopyReceipt createReceipt({
      MoveOperationType op = MoveOperationType.move,
      int? expires,
      int generation = 5,
      String? hash,
      int? size,
      String? sig,
      String receiverFingerprint = 'receiver-sha256-def',
    }) {
      return VerifiedCopyReceipt(
        receiptId: 'receipt-123',
        transferId: 'transfer-456',
        moveOpId: 'move-op-789',
        peerFingerprint: 'peer-sha256-abc',
        receiverFingerprint: receiverFingerprint,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: generation,
        sourceName: 'photo.jpg',
        sourceSize: size ?? testBytes.length,
        destinationPath: destFile.path,
        verifiedBytes: size ?? testBytes.length,
        destinationSha256: hash ?? testHash,
        verifiedAt: 1000,
        operationType: op,
        expiresAt: expires ?? (DateTime.now().millisecondsSinceEpoch + 3600000),
        signature: sig,
      );
    }

    test('validates successfully when all fields match destination file on disk', () async {
      final receipt = createReceipt();
      await expectLater(
        receipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
        ),
        completes,
      );
    });

    test('Invariant 6: rejects authorization if receipt was issued for Copy rather than Move', () async {
      final copyReceipt = createReceipt(op: MoveOperationType.copy);
      expect(
        () => copyReceipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
        ),
        throwsFormatException,
      );
    });

    test('Invariant 7: rejects expired receipts', () async {
      final expiredReceipt = createReceipt(expires: 500);
      expect(
        () => expiredReceipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
          nowMs: 1000,
        ),
        throwsFormatException,
      );
    });

    test('Invariant 4: rejects peer certificate fingerprint mismatch', () async {
      final receipt = createReceipt();
      expect(
        () => receipt.validateForDeletion(
          actualPeerFingerprint: 'attacker-cert-fingerprint',
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
        ),
        throwsFormatException,
      );
    });

    test('Invariant 5: rejects source generation changes (file modified after copy)', () async {
      final receipt = createReceipt();
      expect(
        () => receipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 6, // Changed generation!
        ),
        throwsFormatException,
      );
    });

    test('Invariant 3: rejects if published destination file is missing or altered on disk', () async {
      final receipt = createReceipt();

      // Mutate destination file on disk
      await destFile.writeAsBytes([99, 99]);

      expect(
        () => receipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
          verifyLocalDestination: true,
        ),
        throwsFormatException,
      );
    });

    test('computes deterministic digest and detects tampering during JSON parsing', () {
      final receipt = createReceipt();
      final json = receipt.toJson();
      expect(json['digest'], receipt.digest);

      // Tampered JSON
      json['sourceSize'] = 999999;
      expect(() => VerifiedCopyReceipt.fromJson(json), throwsFormatException);
    });

    test('Cryptographic RSA-2048 signing and signature verification', () {
      final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      final privateKey = pair.privateKey as RSAPrivateKey;
      final publicKey = pair.publicKey as RSAPublicKey;

      final signedReceipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'receipt-sig-1',
        transferId: 'transfer-sig-1',
        moveOpId: 'move-op-sig-1',
        peerFingerprint: 'peer-sha256-abc',
        receiverFingerprint: 'receiver-sha256-def',
        receiverPrivateKey: privateKey,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 5,
        sourceName: 'photo.jpg',
        sourceSize: testBytes.length,
        destinationPath: destFile.path,
        verifiedBytes: testBytes.length,
        destinationSha256: testHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 3600000,
      );

      expect(signedReceipt.signature, isNotNull);
      expect(signedReceipt.signature, isNotEmpty);

      // Verifies correctly with the corresponding public key
      final verified = signedReceipt.verifySignature(trustedReceiverPublicKey: publicKey);
      expect(verified, isTrue);

      // Rejects when using a different key pair
      final otherPair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      final otherPublicKey = otherPair.publicKey as RSAPublicKey;
      expect(signedReceipt.verifySignature(trustedReceiverPublicKey: otherPublicKey), isFalse);

      // Tamper detection: modifying fields invalidates RSA signature
      final tamperedUri = signedReceipt.copyWith(sourceUri: 'content://media/external/images/media/999');
      expect(tamperedUri.verifySignature(trustedReceiverPublicKey: publicKey), isFalse);

      final tamperedHash = signedReceipt.copyWith(destinationSha256: 'deadbeef');
      expect(tamperedHash.verifySignature(trustedReceiverPublicKey: publicKey), isFalse);

      final tamperedSize = signedReceipt.copyWith(verifiedBytes: 123456);
      expect(tamperedSize.verifySignature(trustedReceiverPublicKey: publicKey), isFalse);

      final tamperedGen = signedReceipt.copyWith(sourceGeneration: 99);
      expect(tamperedGen.verifySignature(trustedReceiverPublicKey: publicKey), isFalse);

      final tamperedReceiver = signedReceipt.copyWith(receiverFingerprint: 'attacker-receiver-fp');
      expect(tamperedReceiver.verifySignature(trustedReceiverPublicKey: publicKey), isFalse);
    });

    test('validateForDeletion validates cryptographic signature and receiver fingerprint', () async {
      final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      final privateKey = pair.privateKey as RSAPrivateKey;
      final publicKey = pair.publicKey as RSAPublicKey;

      final signedReceipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'receipt-val-1',
        transferId: 'transfer-val-1',
        moveOpId: 'move-op-val-1',
        peerFingerprint: 'peer-sha256-abc',
        receiverFingerprint: 'receiver-sha256-def',
        receiverPrivateKey: privateKey,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 5,
        sourceName: 'photo.jpg',
        sourceSize: testBytes.length,
        destinationPath: destFile.path,
        verifiedBytes: testBytes.length,
        destinationSha256: testHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 3600000,
      );

      // Validation passes with matching keys and fingerprints
      await expectLater(
        signedReceipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualReceiverFingerprint: 'receiver-sha256-def',
          trustedReceiverPublicKey: publicKey,
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
          requireSignature: true,
        ),
        completes,
      );

      // Fails if receiver fingerprint does not match
      expect(
        () => signedReceipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualReceiverFingerprint: 'wrong-receiver-fingerprint',
          trustedReceiverPublicKey: publicKey,
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
          requireSignature: true,
        ),
        throwsFormatException,
      );

      // Fails if signature is forged / wrong public key
      final otherPair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      expect(
        () => signedReceipt.validateForDeletion(
          actualPeerFingerprint: 'peer-sha256-abc',
          actualReceiverFingerprint: 'receiver-sha256-def',
          trustedReceiverPublicKey: otherPair.publicKey as RSAPublicKey,
          actualSourceUri: 'content://media/external/images/media/42',
          currentSourceGeneration: 5,
          requireSignature: true,
        ),
        throwsFormatException,
      );
    });
  });

  group('MoveReceiptStore Tests', () {
    late Directory tempDir;
    late File storeFile;
    late File destFile;
    late String destHash;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elio_store_test_');
      storeFile = File('${tempDir.path}/move_journal.json');
      destFile = File('${tempDir.path}/photo.jpg');
      await destFile.writeAsBytes([1, 2, 3]);
      destHash = sha256.convert([1, 2, 3]).toString();
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    VerifiedCopyReceipt makeReceipt(String opId, String receiptId) {
      return VerifiedCopyReceipt(
        receiptId: receiptId,
        transferId: 'tx-1',
        moveOpId: opId,
        peerFingerprint: 'peer-fp',
        receiverFingerprint: 'receiver-fp',
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/10',
        sourceMediaId: 10,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'photo.jpg',
        sourceSize: 3,
        destinationPath: destFile.path,
        verifiedBytes: 3,
        destinationSha256: destHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );
    }

    test('records, authorizes, and recovers receipts across store restart', () async {
      final store1 = MoveReceiptStore(storageFile: storeFile);
      final r1 = makeReceipt('op-1', 'rc-1');
      await store1.recordReceipt(r1);

      expect(store1.entries.length, 1);
      expect(store1.entries['rc-1']!.stateMachine.current, MoveState.deletionPending);

      await store1.authorizeDeletion('rc-1');
      expect(store1.entries['rc-1']!.stateMachine.current, MoveState.deletionAuthorized);
      expect(store1.entries['rc-1']!.isConsumed, isTrue);

      // Reload in fresh store instance simulating app restart
      final store2 = MoveReceiptStore(storageFile: storeFile);
      await store2.init();
      expect(store2.entries.length, 1);
      expect(store2.entries['rc-1']!.isConsumed, isTrue);
      expect(store2.entries['rc-1']!.stateMachine.current, MoveState.deletionAuthorized);

      // Replay prevention: cannot re-authorize op-1
      expect(() => store2.authorizeDeletion('rc-1'), throwsFormatException);
    });

    test('re-verifies destination file on disk and blocks authorization if altered or missing', () async {
      final store = MoveReceiptStore(storageFile: storeFile);
      final r1 = makeReceipt('op-reverify', 'rc-rev-1');
      await store.recordReceipt(r1);

      // Destination is intact initially
      expect(await store.reverifyDestination(r1), isTrue);

      // Alter destination file on disk
      await destFile.writeAsBytes([9, 9, 9, 9]);

      // Re-verification fails
      expect(await store.reverifyDestination(r1), isFalse);

      // Attempting to authorize deletion throws StateError
      expect(() => store.authorizeDeletion('rc-rev-1'), throwsStateError);
    });

    test('Invariant 10: rejects recording a duplicate moveOpId', () async {
      final store = MoveReceiptStore(storageFile: storeFile);
      final r1 = makeReceipt('op-repeat', 'rc-1');
      await store.recordReceipt(r1);
      await store.authorizeDeletion('rc-1');

      final r2 = makeReceipt('op-repeat', 'rc-2'); // duplicate opId
      expect(() => store.recordReceipt(r2), throwsFormatException);
    });

    test('tracks unfinished entries across crashes and distinguishes dryRunSuccess', () async {
      final store = MoveReceiptStore(storageFile: storeFile);
      final r1 = makeReceipt('op-crash-1', 'rc-c1');
      final r2 = makeReceipt('op-crash-2', 'rc-c2');

      await store.recordReceipt(r1);
      await store.recordReceipt(r2);

      // rc-c1 transitions to dryRunSuccess (simulated)
      await store.updateState('rc-c1', MoveState.deletionAuthorized);
      await store.updateState('rc-c1', MoveState.deletionRequested);
      await store.updateState('rc-c1', MoveState.dryRunSuccess, isDryRun: true);

      expect(store.entries['rc-c1']!.isDryRun, isTrue);
      expect(store.entries['rc-c1']!.isRealMoveCompleted, isFalse);

      // rc-c2 remains in deletionPending
      final unfinished = store.getUnfinishedEntries();
      expect(unfinished.length, 1);
      expect(unfinished.first.receipt.receiptId, 'rc-c2');
    });
  });

  group('AndroidMoveCoordinator & DryRunBackend Tests', () {
    late Directory tempDir;
    late File storeFile;
    late File destFile;
    late String destHash;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elio_coord_test_');
      storeFile = File('${tempDir.path}/move_journal.json');
      destFile = File('${tempDir.path}/dest.jpg');
      await destFile.writeAsBytes([5, 6, 7]);
      destHash = sha256.convert([5, 6, 7]).toString();
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    VerifiedCopyReceipt makeReceipt() => signedBy('server', VerifiedCopyReceipt(
      receiptId: 'rc-android',
      transferId: 'tx-android',
      moveOpId: 'op-android-1',
      peerFingerprint: 'peer-sha256',
      receiverFingerprint: 'receiver-sha256',
      senderDeviceName: 'Pixel 8',
      sourceUri: 'content://media/external/images/media/77',
      sourceMediaId: 77,
      sourceVolume: 'external',
      sourceGeneration: 2,
      sourceName: 'dest.jpg',
      sourceSize: 3,
      destinationPath: destFile.path,
      verifiedBytes: 3,
      destinationSha256: destHash,
      verifiedAt: 1000,
      operationType: MoveOperationType.move,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
    ));

    test('completes dry-run lifecycle smoothly to dryRunSuccess state without modifying media', () async {
      final backend = AndroidMoveDryRunBackend();
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final state = await coordinator.executeMove(
        receipt: makeReceipt(),
        sent: sentFor(makeReceipt()),
        actualPeerFingerprint: 'peer-sha256',
        trustedReceiverCertificatePem: fixtureCertificate('server'),
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      // Strict requirement: dry-run must produce dryRunSuccess, NEVER MoveState.moved!
      expect(state, MoveState.dryRunSuccess);
      expect(backend.dryRunLog.length, 1);
      expect(backend.dryRunLog.first, contains('[DRY RUN]'));
      expect(store.entries['rc-android']!.stateMachine.current, MoveState.dryRunSuccess);
      expect(store.entries['rc-android']!.isDryRun, isTrue);
      expect(store.entries['rc-android']!.isRealMoveCompleted, isFalse);
    });

    test('DryRunBackend strictly rejects deletion execution when isDryRun is false', () async {
      final backend = AndroidMoveDryRunBackend();
      expect(
        () => backend.requestDeletion(item: sentFor(makeReceipt()), isDryRun: false),
        throwsStateError,
      );
    });

    test('user denial in confirmMove preserves source as sourceRetained', () async {
      final backend = AndroidMoveDryRunBackend();
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final state = await coordinator.executeMove(
        receipt: makeReceipt(),
        sent: sentFor(makeReceipt()),
        actualPeerFingerprint: 'peer-sha256',
        trustedReceiverCertificatePem: fixtureCertificate('server'),
        confirmMoveWithUser: (_) async => false, // User denies!
        isDryRun: true,
      );

      expect(state, MoveState.sourceRetained);
      expect(backend.dryRunLog, isEmpty); // Deletion was never dispatched!
      expect(store.entries['rc-android']!.stateMachine.current, MoveState.sourceRetained);
    });

    test('source modification detected by backend preserves source as sourceRetained', () async {
      final backend = AndroidMoveDryRunBackend(currentSourceGeneration: 3); // Generation changed!
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final state = await coordinator.executeMove(
        receipt: makeReceipt(),
        sent: sentFor(makeReceipt()),
        actualPeerFingerprint: 'peer-sha256',
        trustedReceiverCertificatePem: fixtureCertificate('server'),
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(state, MoveState.sourceRetained);
      expect(store.entries['rc-android']!.stateMachine.current, MoveState.sourceRetained);
    });

    test('network loss or timeout during deletion reports uncertain state', () async {
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.uncertain);
      final store = MoveReceiptStore(storageFile: storeFile);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final state = await coordinator.executeMove(
        receipt: makeReceipt(),
        sent: sentFor(makeReceipt()),
        actualPeerFingerprint: 'peer-sha256',
        trustedReceiverCertificatePem: fixtureCertificate('server'),
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(state, MoveState.uncertain);
      expect(store.entries['rc-android']!.stateMachine.current, MoveState.uncertain);
    });
  });

  group('IosMoveDryRunBackend & MoveSourceAsset Tests', () {
    final receipt = VerifiedCopyReceipt(
      receiptId: 'rc-ios',
      transferId: 'tx-ios',
      moveOpId: 'op-ios-1',
      peerFingerprint: 'ios-peer-fp',
      receiverFingerprint: 'receiver-fp',
      senderDeviceName: 'iPhone 15',
      sourceUri: 'ph://9F924D80-A0E4-4823-B2B7-6F78248FEA80/L0/001',
      sourceMediaId: 100,
      sourceVolume: 'photos',
      sourceGeneration: 0,
      sourceName: 'IMG_0001.HEIC',
      sourceSize: 1000,
      destinationPath: 'C:/fake/path/IMG_0001.HEIC',
      verifiedBytes: 1000,
      destinationSha256: 'deadbeef',
      verifiedAt: 1000,
      operationType: MoveOperationType.move,
      expiresAt: 2000000,
    );

    test('IosMoveDryRunBackend strictly rejects deletion execution when isDryRun is false', () async {
      final backend = IosMoveDryRunBackend();
      const asset = MoveSourceAsset(
        platform: MovePlatform.ios,
        identifier: 'test-id',
        name: 'test.jpg',
        mimeType: 'image/jpeg',
        size: 100,
        sha256: 'abc',
        components: [
          MoveAssetComponent(
            name: 'test.jpg',
            mimeType: 'image/jpeg',
            size: 100,
            sha256: 'abc',
            isPrimary: true,
          ),
        ],
      );

      expect(
        () => backend.requestDeletion(receipt: receipt, asset: asset, isDryRun: false),
        throwsStateError,
      );
    });

    test('rejects Live Photo Move if paired video component is missing', () async {
      final backend = IosMoveDryRunBackend();

      const incompleteLivePhoto = MoveSourceAsset(
        platform: MovePlatform.ios,
        identifier: '9F924D80-A0E4-4823-B2B7-6F78248FEA80/L0/001',
        name: 'IMG_0001.HEIC',
        mimeType: 'image/heic',
        size: 1000,
        sha256: 'deadbeef',
        isLivePhoto: true,
        components: [
          MoveAssetComponent(
            name: 'IMG_0001.HEIC',
            mimeType: 'image/heic',
            size: 1000,
            sha256: 'deadbeef',
            isPrimary: true,
          ),
          // Missing .MOV video component!
        ],
      );

      expect(incompleteLivePhoto.isReadyForMove, isFalse);

      final result = await backend.requestDeletion(
        receipt: receipt,
        asset: incompleteLivePhoto,
        isDryRun: true,
      );

      expect(result.outcome, IosMoveOutcome.incompleteComponents);
    });

    test('rejects Move if asset master is in iCloud only', () async {
      final backend = IosMoveDryRunBackend();

      const cloudAsset = MoveSourceAsset(
        platform: MovePlatform.ios,
        identifier: '9F924D80-A0E4-4823-B2B7-6F78248FEA80/L0/002',
        name: 'IMG_0002.HEIC',
        mimeType: 'image/heic',
        size: 2000,
        sha256: 'cafebabe',
        isCloudPlaceholder: true, // In iCloud!
      );

      expect(cloudAsset.isReadyForMove, isFalse);

      final result = await backend.requestDeletion(
        receipt: receipt,
        asset: cloudAsset,
        isDryRun: true,
      );

      expect(result.outcome, IosMoveOutcome.cloudOnlyAsset);
    });
  });
}
