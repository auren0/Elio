import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:elio/core/move/android_move_foundation.dart';
import 'package:elio/core/move/android_move_gate.dart';
import 'package:elio/core/move/move_receipt.dart';
import 'package:elio/core/move/move_receipt_store.dart';
import 'package:elio/core/move/move_state.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/move_expectations.dart';

Future<List<int>> fixture(String name) =>
    File('test/fixtures/tls/$name').readAsBytes();

Future<String> certFingerprint(String name) async {
  final pem = utf8.decode(await fixture(name));
  return sha256
      .convert(base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
      .toString();
}

Future<TransferIdentity> loadIdentity(String role, String peer) async {
  final certBytes = await fixture('$role.pem');
  final keyBytes = await fixture('$role.key');
  final certPem = utf8.decode(certBytes);
  final keyPem = utf8.decode(keyBytes);
  final ownFp = sha256
      .convert(base64.decode(certPem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
      .toString();

  return TransferIdentity(
    certificate: certBytes,
    privateKey: keyBytes,
    trustedCa: await fixture('ca.pem'),
    peerSha256: await certFingerprint('$peer.pem'),
    privateKeyPem: keyPem,
    certificatePem: certPem,
    ownFingerprint: ownFp,
  );
}

CompanionItem makeItem(
  String hash,
  int size, {
  String? session,
  String? token,
  String uri = 'content://media/external/images/media/701',
  int id = 701,
  int generation = 12,
  String name = 'disposable_test.jpg',
}) =>
    CompanionItem(
      sessionId: session ?? newCompanionId(),
      itemId: token ?? newCompanionId(),
      uri: uri,
      volume: 'external',
      mediaId: id,
      generation: generation,
      storeVersion: 'v1',
      name: name,
      mimeType: 'image/jpeg',
      size: size,
      androidApi: 34,
      sha256: hash,
      expiresAt: DateTime.now().add(const Duration(minutes: 10)).millisecondsSinceEpoch,
    );

void main() {
  group('Android Move Phase 2.1 — End-to-End Safety Audit Tests', () {
    late Directory root;
    late Directory approvedDestination;
    late File storeFile;
    late TransferIdentity serverIdentity;
    late TransferIdentity clientIdentity;
    late String serverCertPem;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('elio_move_e2e_');
      approvedDestination = await Directory('${root.path}/approved_destination').create();
      storeFile = File('${root.path}/move_journal.json');

      serverIdentity = await loadIdentity('server', 'client');
      clientIdentity = await loadIdentity('client', 'server');
      serverCertPem = utf8.decode(await fixture('server.pem'));

      AndroidMoveTestGate.setTestMode(false);
    });

    tearDown(() async {
      AndroidMoveTestGate.setTestMode(false);
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('1. Full E2E Move: Copy -> Windows Destination Verify -> Signed Receipt -> Phone MediaStore Trash', () async {
      // Step 1 & 2: Test media selected and test mode enabled
      AndroidMoveTestGate.setTestMode(true);
      expect(AndroidMoveTestGate.isTestModeEnabled, isTrue);

      final testBytes = List<int>.generate(2048, (i) => (i * 7) % 256);
      final sourceFile = File('${root.path}/test_source.jpg')..writeAsBytesSync(testBytes);
      final testHash = sha256.convert(testBytes).toString();
      final selectedItem = makeItem(testHash, testBytes.length);

      // Windows receiver bound on loopback
      final listener = await AndroidCompanionTransfer.bind(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: serverIdentity,
      );

      try {
        // Step 4 & 5 & 6: Windows receives, publishes, independently verifies, and issues signed Move receipt
        final receiveFuture = listener.first.then(
          (socket) => AndroidCompanionTransfer.receive(
            socket: socket,
            identity: serverIdentity,
            destination: approvedDestination,
            maxBytes: 10 * 1024 * 1024,
            replayGuard: CompanionReplayGuard(),
            approve: (item) async => true,
          ),
        );

        // Step 3: Phone transfers original to Windows requesting Move
        final moveOpId = 'op-${newCompanionId()}';
        final returnedReceipt = await AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          item: selectedItem,
          stagedOriginal: sourceFile,
          isMove: true,
          moveOpId: moveOpId,
        );

        final companionReceipt = await receiveFuture;

        // Step 5 verification: Published destination exists and SHA-256 matches
        expect(await companionReceipt.file.exists(), isTrue);
        expect(await companionReceipt.file.length(), testBytes.length);

        // Step 6 & 7 verification: Genuine signed receipt received over TLS
        expect(returnedReceipt, isNotNull);
        final receipt = returnedReceipt!;
        expect(receipt.moveOpId, moveOpId);
        expect(receipt.operationType, MoveOperationType.move);
        expect(receipt.destinationPath, companionReceipt.file.path);
        expect(receipt.destinationSha256, testHash);
        expect(receipt.verifiedBytes, testBytes.length);
        expect(receipt.signature, isNotNull);

        // Step 8: Phone verifies cryptographic signature against trusted Windows certificate
        final isValidSignature = receipt.verifySignature(trustedReceiverCertificatePem: serverCertPem);
        expect(isValidSignature, isTrue);

        // Step 9, 10, 11, 12: Coordinator validates and dispatches to mock MediaStore backend
        final store = MoveReceiptStore(storageFile: storeFile);
        final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.success);
        final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

        final moveResult = await coordinator.executeMove(
          receipt: receipt,
          // What the phone itself sent, not values read back from the receipt.
          sent: SentMoveItem(
            moveOpId: moveOpId,
            sourceUri: selectedItem.uri,
            mediaId: selectedItem.mediaId,
            name: selectedItem.name,
            size: selectedItem.size,
            generation: selectedItem.generation,
            sha256: selectedItem.sha256,
          ),
          actualPeerFingerprint: clientIdentity.ownFingerprint!,
          actualReceiverFingerprint: serverIdentity.ownFingerprint!,
          trustedReceiverCertificatePem: serverCertPem,
          confirmMoveWithUser: (_) async => true,
          isDryRun: true, // Dry run for automated test safety
        );

        // Step 13: Outcome verified
        expect(moveResult, MoveState.dryRunSuccess);
        expect(store.entries[receipt.receiptId]!.isDryRun, isTrue);
        expect(backend.dryRunLog.length, 1);
      } finally {
        await listener.close();
      }
    });

    test('2. Critical check: Copy receipt can NEVER authorize Move', () async {
      final receipt = VerifiedCopyReceipt(
        receiptId: 'rc-copy-only',
        transferId: 'tx-1',
        moveOpId: 'op-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'img.jpg',
        sourceSize: 10,
        destinationPath: '${approvedDestination.path}/img.jpg',
        verifiedBytes: 10,
        destinationSha256: 'deadbeef',
        verifiedAt: 1000,
        operationType: MoveOperationType.copy, // Copy, NOT move!
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      expect(
        () => receipt.validateForDeletion(
          actualPeerFingerprint: clientIdentity.ownFingerprint!,
          actualReceiverFingerprint: serverIdentity.ownFingerprint!,
          trustedReceiverCertificatePem: serverCertPem,
          actualSourceUri: receipt.sourceUri,
          currentSourceGeneration: 1,
        ),
        throwsFormatException,
      );
    });

    test('3. Critical check: Local fake receipt is rejected by signature verification', () async {
      // An attacker or local code creates a receipt with forged fields and fake signature
      final fakeReceipt = VerifiedCopyReceipt(
        receiptId: 'fake-rc-1',
        transferId: 'fake-tx-1',
        moveOpId: 'fake-op-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'img.jpg',
        sourceSize: 10,
        destinationPath: '${approvedDestination.path}/img.jpg',
        verifiedBytes: 10,
        destinationSha256: 'deadbeef',
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
        signature: base64.encode(List<int>.filled(256, 1)), // Fake signature!
      );

      expect(
        () => fakeReceipt.validateForDeletion(
          actualPeerFingerprint: clientIdentity.ownFingerprint!,
          actualReceiverFingerprint: serverIdentity.ownFingerprint!,
          trustedReceiverCertificatePem: serverCertPem,
          actualSourceUri: fakeReceipt.sourceUri,
          currentSourceGeneration: 1,
          requireSignature: true,
        ),
        throwsFormatException,
      );
    });

    test('4. Critical check: Standard Copy transfer does not transmit Move receipt', () async {
      final testBytes = [1, 2, 3, 4];
      final sourceFile = File('${root.path}/copy_source.jpg')..writeAsBytesSync(testBytes);
      final testHash = sha256.convert(testBytes).toString();
      final selectedItem = makeItem(testHash, testBytes.length);

      final listener = await AndroidCompanionTransfer.bind(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: serverIdentity,
      );

      try {
        final receiveFuture = listener.first.then(
          (socket) => AndroidCompanionTransfer.receive(
            socket: socket,
            identity: serverIdentity,
            destination: approvedDestination,
            maxBytes: 1024 * 1024,
            replayGuard: CompanionReplayGuard(),
            approve: (_) async => true,
          ),
        );

        // Standard Copy transfer (isMove = false)
        final returnedReceipt = await AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: listener.port,
          identity: clientIdentity,
          tlsServerName: 'localhost',
          item: selectedItem,
          stagedOriginal: sourceFile,
          isMove: false,
        );

        await receiveFuture;

        // Returns null Move receipt because it was issued as Copy!
        expect(returnedReceipt, isNull);
      } finally {
        await listener.close();
      }
    });

    test('5. Critical check: Destination file mutation blocks Move authorization', () async {
      final testBytes = [1, 2, 3];
      final testFile = File('${approvedDestination.path}/mutated.jpg')..writeAsBytesSync(testBytes);
      final testHash = sha256.convert(testBytes).toString();

      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-dest-mutate',
        transferId: 'tx-1',
        moveOpId: 'op-mutate-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'mutated.jpg',
        sourceSize: testBytes.length,
        destinationPath: testFile.path,
        verifiedBytes: testBytes.length,
        destinationSha256: testHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      await store.recordReceipt(receipt);

      // Destination file mutated on disk
      await testFile.writeAsBytes([9, 9, 9, 9, 9]);

      // Reverification fails
      expect(await store.reverifyDestination(receipt), isFalse);

      // Authorization throws StateError
      expect(() => store.authorizeDeletion(receipt.receiptId), throwsStateError);
    });

    test('6. Critical check: Source generation change preserves source original', () async {
      final testBytes = [1, 2, 3];
      final testFile = File('${approvedDestination.path}/source_gen.jpg')..writeAsBytesSync(testBytes);
      final testHash = sha256.convert(testBytes).toString();

      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-src-gen',
        transferId: 'tx-1',
        moveOpId: 'op-src-gen-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'source_gen.jpg',
        sourceSize: testBytes.length,
        destinationPath: testFile.path,
        verifiedBytes: testBytes.length,
        destinationSha256: testHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      final backend = AndroidMoveDryRunBackend();
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      // Source generation changed from 1 to 2 (file edited on device)
      expect(
        () => receipt.validateForDeletion(
          actualPeerFingerprint: clientIdentity.ownFingerprint!,
          actualReceiverFingerprint: serverIdentity.ownFingerprint!,
          trustedReceiverCertificatePem: serverCertPem,
          actualSourceUri: receipt.sourceUri,
          currentSourceGeneration: 2,
        ),
        throwsFormatException,
      );

      backend.currentSourceGeneration = 2;
      final outcome = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(outcome, MoveState.sourceRetained);
    });

    test('7. Critical check: User denial in system dialog preserves source original', () async {
      final testBytes = [1, 2, 3];
      final testFile = File('${approvedDestination.path}/denied.jpg')..writeAsBytesSync(testBytes);
      final testHash = sha256.convert(testBytes).toString();

      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-denied',
        transferId: 'tx-1',
        moveOpId: 'op-denied-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'denied.jpg',
        sourceSize: testBytes.length,
        destinationPath: testFile.path,
        verifiedBytes: testBytes.length,
        destinationSha256: testHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      // User denies in system dialog
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.userDenied);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final outcome = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(outcome, MoveState.sourceRetained);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.sourceRetained);
    });

    test('8. Critical check: Network loss reports uncertain and does not retry trash', () async {
      final testBytes = [1, 2, 3];
      final testFile = File('${approvedDestination.path}/netloss.jpg')..writeAsBytesSync(testBytes);
      final testHash = sha256.convert(testBytes).toString();

      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-netloss',
        transferId: 'tx-1',
        moveOpId: 'op-netloss-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel',
        sourceUri: 'content://media/external/images/media/42',
        sourceMediaId: 42,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'netloss.jpg',
        sourceSize: testBytes.length,
        destinationPath: testFile.path,
        verifiedBytes: testBytes.length,
        destinationSha256: testHash,
        verifiedAt: 1000,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.uncertain);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final outcome = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(outcome, MoveState.uncertain);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.uncertain);

      // Reconciliation queries status without re-dispatching trash request
      final reconciled = await coordinator.reconcileUnfinishedMove(
        receiptId: receipt.receiptId,
        isDryRun: true,
      );
      // Because backend simulated status was active, source preserved
      expect(reconciled, MoveState.sourceRetained);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.sourceRetained);
    });

    test('9. Critical check: Test gate is disabled by default and blocks unapproved operations', () {
      expect(AndroidMoveTestGate.isTestModeEnabled, isFalse);
      expect(
        () => AndroidMoveTestGate.assertMoveAllowed(isDryRun: false),
        throwsStateError,
      );
    });

    test('10. Physical-device fix: Remote Windows destination path is not opened locally on Android, but validated via signed receipt', () async {
      AndroidMoveTestGate.setTestMode(true);

      // Construct a signed receipt pointing to an inaccessible Windows filesystem path
      const remoteWindowsPath = r'C:\Users\Desktop\WindowsDestination\IMG_2024.jpg';
      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-remote-win-1',
        transferId: 'tx-remote-1',
        moveOpId: 'op-remote-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/888',
        sourceMediaId: 888,
        sourceVolume: 'external',
        sourceGeneration: 10,
        sourceName: 'IMG_2024.jpg',
        sourceSize: 5000,
        destinationPath: remoteWindowsPath,
        verifiedBytes: 5000,
        destinationSha256: 'a' * 64,
        verifiedAt: DateTime.now().millisecondsSinceEpoch,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.success);
      // Production setting on Android: verifyLocalDestination is false
      final coordinator = AndroidMoveCoordinator(
        backend: backend,
        receiptStore: store,
        verifyLocalDestination: false,
      );

      // Coordinator succeeds because Android validates the RSA signature, not local disk path
      final result = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(result, MoveState.dryRunSuccess);
      expect(backend.dryRunLog.length, 1);
      expect(backend.dryRunLog.first, contains('requestBatchDeletion'));
    });

    test('11. Missing receipt: When no receipt is returned, Move cannot be authorized', () async {
      AndroidMoveTestGate.setTestMode(true);
      final store = MoveReceiptStore(storageFile: storeFile);
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.success);
      final coordinator = AndroidMoveCoordinator(backend: backend, receiptStore: store);

      final results = await coordinator.executeBatchMove(
        receipts: [],
        sentItems: const [],
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmBatchMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(results, isEmpty);
      expect(backend.dryRunLog, isEmpty);
    });

    test('12. User cancellation in system dialog preserves source item as sourceRetained', () async {
      AndroidMoveTestGate.setTestMode(true);
      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-user-cancel-1',
        transferId: 'tx-cancel-1',
        moveOpId: 'op-cancel-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/999',
        sourceMediaId: 999,
        sourceVolume: 'external',
        sourceGeneration: 4,
        sourceName: 'cancelled_photo.jpg',
        sourceSize: 1234,
        destinationPath: r'C:\Windows\Dest\cancelled_photo.jpg',
        verifiedBytes: 1234,
        destinationSha256: 'b' * 64,
        verifiedAt: DateTime.now().millisecondsSinceEpoch,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      final backend = AndroidMoveDryRunBackend(simulatedOutcome: AndroidMoveOutcome.userDenied);
      final coordinator = AndroidMoveCoordinator(
        backend: backend,
        receiptStore: store,
        verifyLocalDestination: false,
      );

      final result = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(result, MoveState.sourceRetained);
      expect(store.entries[receipt.receiptId]!.stateMachine.current, MoveState.sourceRetained);
      expect(coordinator.lastErrorReason, contains('denied system permission'));
    });

    test('13. MediaStore source mismatch (generation changed) aborts Move and retains original', () async {
      AndroidMoveTestGate.setTestMode(true);
      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-gen-changed-1',
        transferId: 'tx-gen-1',
        moveOpId: 'op-gen-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/777',
        sourceMediaId: 777,
        sourceVolume: 'external',
        sourceGeneration: 5,
        sourceName: 'edited_photo.jpg',
        sourceSize: 2000,
        destinationPath: r'C:\Windows\Dest\edited_photo.jpg',
        verifiedBytes: 2000,
        destinationSha256: 'c' * 64,
        verifiedAt: DateTime.now().millisecondsSinceEpoch,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      // Simulate that the file on device was edited after copy (generation is now 6)
      final backend = AndroidMoveDryRunBackend(
        simulatedOutcome: AndroidMoveOutcome.sourceModified,
        currentSourceGeneration: 6,
      );
      final coordinator = AndroidMoveCoordinator(
        backend: backend,
        receiptStore: store,
        verifyLocalDestination: false,
      );

      final result = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(result, MoveState.sourceRetained);
      expect(coordinator.lastErrorReason, contains('generation'));
    });

    test('14. Native backend failure records MoveState.failed and retains source', () async {
      AndroidMoveTestGate.setTestMode(true);
      final receipt = VerifiedCopyReceipt.createSigned(
        receiptId: 'rc-err-1',
        transferId: 'tx-err-1',
        moveOpId: 'op-err-1',
        peerFingerprint: clientIdentity.ownFingerprint!,
        receiverFingerprint: serverIdentity.ownFingerprint!,
        receiverPrivateKey: serverIdentity.privateKeyPem!,
        senderDeviceName: 'Pixel 8',
        sourceUri: 'content://media/external/images/media/666',
        sourceMediaId: 666,
        sourceVolume: 'external',
        sourceGeneration: 1,
        sourceName: 'error_photo.jpg',
        sourceSize: 3000,
        destinationPath: r'C:\Windows\Dest\error_photo.jpg',
        verifiedBytes: 3000,
        destinationSha256: 'd' * 64,
        verifiedAt: DateTime.now().millisecondsSinceEpoch,
        operationType: MoveOperationType.move,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 100000,
      );

      final store = MoveReceiptStore(storageFile: storeFile);
      final backend = AndroidMoveDryRunBackend(
        simulatedOutcome: AndroidMoveOutcome.error,
        simulatedError: 'MediaStore IPC failed',
      );
      final coordinator = AndroidMoveCoordinator(
        backend: backend,
        receiptStore: store,
        verifyLocalDestination: false,
      );

      final result = await coordinator.executeMove(
        receipt: receipt,
        sent: sentFor(receipt),
        actualPeerFingerprint: clientIdentity.ownFingerprint!,
        actualReceiverFingerprint: serverIdentity.ownFingerprint!,
        trustedReceiverCertificatePem: serverCertPem,
        confirmMoveWithUser: (_) async => true,
        isDryRun: true,
      );

      expect(result, MoveState.failed);
      expect(coordinator.lastErrorReason, contains('MediaStore IPC failed'));
    });
  });
}
