import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_batch_manifest.dart';
import 'package:elio/core/transfers/companion_receiver.dart';
import 'package:elio/core/transfers/companion_transfer_log.dart';
import 'package:elio/core/transfers/companion_transfer_tracker.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:elio/core/transfers/transfer_formatting.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> fixture(String name) =>
    File('test/fixtures/tls/$name').readAsBytes();

Future<String> testFingerprint(String name) async {
  final pem = utf8.decode(await fixture(name));
  return sha256
      .convert(base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
      .toString();
}

Future<TransferIdentity> testIdentity(String role, String peer) async =>
    TransferIdentity(
      certificate: await fixture('$role.pem'),
      privateKey: await fixture('$role.key'),
      trustedCa: await fixture('ca.pem'),
      peerSha256: await testFingerprint('$peer.pem'),
    );

CompanionItem testItem(
  String hash,
  int size, {
  String? session,
  String? token,
  String name = 'file.jpg',
  String mime = 'image/jpeg',
  int id = 42,
}) => CompanionItem(
  sessionId: session ?? newCompanionId(),
  itemId: token ?? newCompanionId(),
  uri: 'content://media/external/images/media/$id',
  volume: 'external',
  mediaId: id,
  generation: 8,
  storeVersion: 'version',
  name: name,
  mimeType: mime,
  size: size,
  androidApi: 33,
  sha256: hash,
  expiresAt: DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
);

void main() {
  late Directory tempDir;
  late Directory destDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('elio_batch_test_');
    destDir = await Directory('${tempDir.path}/destination').create();
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('Priority 1: Secure batch approval and manifest validation', () {
    test('computes deterministic manifest hash binding ordered items', () {
      final session = newCompanionId();
      final item1 = testItem('1111111111111111111111111111111111111111111111111111111111111111', 100, session: session, id: 1);
      final item2 = testItem('2222222222222222222222222222222222222222222222222222222222222222', 200, session: session, id: 2);

      final manifest1 = CompanionBatchManifest(
        batchId: 'batch-1',
        sessionId: session,
        items: [item1, item2],
        createdAt: 1000,
        senderDeviceName: 'Pixel 8',
      );

      final manifest2 = CompanionBatchManifest(
        batchId: 'batch-1',
        sessionId: session,
        items: [item1, item2],
        createdAt: 1000,
        senderDeviceName: 'Pixel 8',
      );

      expect(manifest1.manifestHash, manifest2.manifestHash);
      expect(manifest1.totalFiles, 2);
      expect(manifest1.totalBytes, 300);

      // Reordered items change the manifest hash
      final reversedManifest = CompanionBatchManifest(
        batchId: 'batch-1',
        sessionId: session,
        items: [item2, item1],
        createdAt: 1000,
      );
      expect(reversedManifest.manifestHash, isNot(manifest1.manifestHash));
    });

    test('validates ordered items and rejects item substitution or unexpected order', () {
      final session = newCompanionId();
      final item1 = testItem('1111111111111111111111111111111111111111111111111111111111111111', 100, session: session, id: 1);
      final item2 = testItem('2222222222222222222222222222222222222222222222222222222222222222', 200, session: session, id: 2);

      final manifest = CompanionBatchManifest(
        batchId: 'batch-1',
        sessionId: session,
        items: [item1, item2],
        createdAt: 1000,
      );

      final approval = CompanionBatchApproval(
        manifest: manifest,
        destinationPath: destDir.path,
        approvedAt: 1000,
        now: () => 1000,
        peerSha256: 'trusted_peer_sha256',
      );

      // First item succeeds
      approval.verifyNextItem(
        item1,
        actualPeerSha256: 'trusted_peer_sha256',
        actualDestination: destDir.path,
      );
      expect(approval.nextIndex, 1);

      // Submitting item1 again is rejected (duplicate / out of order)
      expect(
        () => approval.verifyNextItem(
          item1,
          actualPeerSha256: 'trusted_peer_sha256',
          actualDestination: destDir.path,
        ),
        throwsFormatException,
      );

      // Submitting item2 succeeds
      approval.verifyNextItem(
        item2,
        actualPeerSha256: 'trusted_peer_sha256',
        actualDestination: destDir.path,
      );
      expect(approval.nextIndex, 2);

      // Submitting extra item beyond manifest is rejected
      final item3 = testItem('3333333333333333333333333333333333333333333333333333333333333333', 300, session: session, id: 3);
      expect(
        () => approval.verifyNextItem(
          item3,
          actualPeerSha256: 'trusted_peer_sha256',
          actualDestination: destDir.path,
        ),
        throwsFormatException,
      );
    });

    test('rejects items if peer or destination does not match approved scope', () {
      final session = newCompanionId();
      final item1 = testItem('1111111111111111111111111111111111111111111111111111111111111111', 100, session: session, id: 1);

      final manifest = CompanionBatchManifest(
        batchId: 'batch-1',
        sessionId: session,
        items: [item1],
        createdAt: 1000,
      );

      final approval = CompanionBatchApproval(
        manifest: manifest,
        destinationPath: destDir.path,
        approvedAt: 1000,
        now: () => 1000,
        peerSha256: 'expected_peer',
      );

      // Peer mismatch
      expect(
        () => approval.verifyNextItem(
          item1,
          actualPeerSha256: 'attacker_peer',
          actualDestination: destDir.path,
        ),
        throwsFormatException,
      );

      // Destination mismatch
      expect(
        () => approval.verifyNextItem(
          item1,
          actualPeerSha256: 'expected_peer',
          actualDestination: '/different/path',
        ),
        throwsFormatException,
      );

      // Cancelled approval
      approval.cancel();
      expect(
        () => approval.verifyNextItem(
          item1,
          actualPeerSha256: 'expected_peer',
          actualDestination: destDir.path,
        ),
        throwsFormatException,
      );

      // Expired approval (> 60 minutes)
      final expiredApproval = CompanionBatchApproval(
        manifest: manifest,
        destinationPath: destDir.path,
        approvedAt: 1000,
        now: () => 1000 + const Duration(minutes: 61).inMilliseconds,
        peerSha256: 'expected_peer',
      );
      expect(
        () => expiredApproval.verifyNextItem(
          item1,
          actualPeerSha256: 'expected_peer',
          actualDestination: destDir.path,
        ),
        throwsFormatException,
      );
    });
  });

  group('Priority 2: Real live transfer progress & byte accounting', () {
    test('tracks byte progression monotonically and computes throughput rate', () async {
      final tracker = CompanionTransferTracker(
        totalFiles: 2,
        totalBytes: 1000,
      );
      tracker.start();

      expect(tracker.state, CompanionTransferState.preparing);
      expect(tracker.transferredBytes, 0);

      tracker.startFile('video.mp4', 600);
      expect(tracker.state, CompanionTransferState.transferring);
      expect(tracker.currentFileName, 'video.mp4');

      tracker.updateFileProgress(300);
      expect(tracker.transferredBytes, 300);
      expect(tracker.report().overallProgress, closeTo(0.3, 0.01));
      expect(tracker.report().currentFileProgress, closeTo(0.5, 0.01));

      tracker.markVerifying();
      expect(tracker.state, CompanionTransferState.verifying);

      tracker.finishFile(600);
      expect(tracker.completedFiles, 1);
      expect(tracker.verifiedBytes, 600);
      expect(tracker.transferredBytes, 600);

      tracker.startFile('photo.jpg', 400);
      tracker.updateFileProgress(400);
      tracker.finishFile(400);
      tracker.setState(CompanionTransferState.completed);

      expect(tracker.completedFiles, 2);
      expect(tracker.verifiedBytes, 1000);
      expect(tracker.transferredBytes, 1000);
      expect(tracker.report().overallProgress, 1.0);
      tracker.dispose();
    });

    test('suppresses ETA when not transferring or speed is unavailable', () {
      final tracker = CompanionTransferTracker(
        totalFiles: 1,
        totalBytes: 5000,
      );
      tracker.start();

      // In preparing state, ETA is null
      expect(tracker.estimatedRemaining, isNull);

      tracker.setState(CompanionTransferState.awaitingApproval);
      expect(tracker.estimatedRemaining, isNull);

      tracker.startFile('video.mp4', 5000);
      // Immediately after start (< 2 seconds), smoothed rate is null, so ETA is null
      expect(tracker.estimatedRemaining, isNull);

      tracker.dispose();
    });
  });

  group('Priority 3: In-memory transfer log session', () {
    test('records file entries, counts, and aggregates bytes', () {
      final store = CompanionTransferLogStore.instance;
      store.clear();

      final session = store.startSession(
        sessionId: 'test-session',
        peerDeviceName: 'Pixel 8',
      );

      session.add(CompanionLogEntry(
        name: 'IMG_001.jpg',
        size: 2000,
        status: CompanionLogStatus.success,
        timestamp: DateTime.now(),
        sha256: 'hash1',
      ));

      session.add(CompanionLogEntry(
        name: 'VID_002.mp4',
        size: 8000,
        status: CompanionLogStatus.failed,
        timestamp: DateTime.now(),
        error: 'Network connection lost',
      ));

      expect(session.totalFiles, 2);
      expect(session.successfulCount, 1);
      expect(session.failedCount, 1);
      expect(session.totalBytes, 10000);
      expect(session.verifiedBytes, 2000);
      expect(store.sessions.length, 1);
    });
  });

  group('Formatting utilities and RU/EN localization', () {
    test('formats bytes, speeds and duration correctly', () {
      expect(TransferFormatting.formatBytes(500), '500 B');
      expect(TransferFormatting.formatBytes(1536), '1.5 KiB');
      expect(TransferFormatting.formatBytes(1536, isRussian: true), '1,5 KiB');
      expect(TransferFormatting.formatBytes(50 * 1024 * 1024), '50.0 MiB');

      expect(TransferFormatting.formatSpeed(null), '—');
      expect(TransferFormatting.formatSpeed(2 * 1024 * 1024), '2.0 MiB/s');
      expect(TransferFormatting.formatSpeed(2 * 1024 * 1024, isRussian: true), '2,0 MiB/с');

      expect(TransferFormatting.formatDuration(const Duration(minutes: 2, seconds: 5)), '02:05');
      expect(TransferFormatting.formatDuration(const Duration(hours: 1, minutes: 2, seconds: 5)), '1:02:05');

      expect(TransferFormatting.formatEta(null), 'Calculating…');
      expect(TransferFormatting.formatEta(null, isRussian: true), 'Расчёт оставшегося времени…');
      expect(TransferFormatting.formatEta(const Duration(seconds: 45)), 'Less than a minute remaining');
      expect(TransferFormatting.formatEta(const Duration(seconds: 45), isRussian: true), 'Менее минуты');
      expect(TransferFormatting.formatEta(const Duration(minutes: 3, seconds: 12)), '3 min 12 sec');
      expect(TransferFormatting.formatEta(const Duration(minutes: 3, seconds: 12), isRussian: true), '3 мин 12 сек');
    });
  });

  group('Issue 1 End-to-end batch approval integration tests', () {
    Future<int> freePort(InternetAddress address) async {
      final socket = await ServerSocket.bind(address, 0);
      final port = socket.port;
      await socket.close();
      return port;
    }

    test('transfers 5 files with ONE batch approval when strict mode is OFF', () async {
      final serverId = await testIdentity('server', 'client');
      final clientId = await testIdentity('client', 'server');

      final session = newCompanionId();
      final items = <CompanionItem>[];
      final files = <File>[];
      for (var i = 0; i < 5; i++) {
        final content = [i, i + 1, i + 2, 42];
        final hash = sha256.convert(content).toString();
        final file = File('${tempDir.path}/stage_$i.jpg')..writeAsBytesSync(content);
        files.add(file);
        items.add(testItem(hash, content.length, session: session, token: newCompanionId(), id: 10 + i, name: 'photo_$i.jpg'));
      }

      final manifest = CompanionBatchManifest(
        batchId: newCompanionId(),
        sessionId: session,
        items: items,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        senderDeviceName: 'Pixel 8',
      );

      var batchApprovalCalls = 0;
      var perFileApprovalCalls = 0;
      final receipts = <CompanionReceipt>[];

      final receiver = CompanionReceiverController(
        identityProvider: () async => serverId,
        approve: (item) async {
          perFileApprovalCalls++;
          return true;
        },
        approveBatch: (m) async {
          batchApprovalCalls++;
          return true;
        },
        replayGuard: CompanionReplayGuard(),
        onReceipt: receipts.add,
        strictPerFileApproval: false,
      );

      final bindPort = await freePort(InternetAddress.loopbackIPv4);
      final started = await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: bindPort,
        destination: destDir,
      );
      expect(started, isTrue);

      try {
        for (var i = 0; i < 5; i++) {
          await AndroidCompanionTransfer.send(
            host: '127.0.0.1',
            port: receiver.port!,
            identity: clientId,
            tlsServerName: 'localhost',
            item: items[i],
            stagedOriginal: files[i],
            batchManifest: manifest,
          );
        }

        for (var wait = 0; wait < 50 && receipts.length < 5; wait++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        expect(batchApprovalCalls, 1, reason: 'Batch approval must be called exactly once');
        expect(perFileApprovalCalls, 0, reason: 'Per-file approval must not be called when batch approval is active');
        expect(receipts.length, 5);
        expect(receiver.currentBatchApproval, isNull, reason: 'Batch approval should be cleared when batch completes');
      } finally {
        await receiver.stop();
        receiver.dispose();
      }
    });

    test('prompts for each file individually when strict per-file approval is ON', () async {
      final serverId = await testIdentity('server', 'client');
      final clientId = await testIdentity('client', 'server');

      final session = newCompanionId();
      final items = <CompanionItem>[];
      final files = <File>[];
      for (var i = 0; i < 3; i++) {
        final content = [10 + i, 20 + i];
        final hash = sha256.convert(content).toString();
        final file = File('${tempDir.path}/stage_strict_$i.jpg')..writeAsBytesSync(content);
        files.add(file);
        items.add(testItem(hash, content.length, session: session, token: newCompanionId(), id: 20 + i, name: 'strict_$i.jpg'));
      }

      final manifest = CompanionBatchManifest(
        batchId: newCompanionId(),
        sessionId: session,
        items: items,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      var batchApprovalCalls = 0;
      var perFileApprovalCalls = 0;
      final receipts = <CompanionReceipt>[];

      final receiver = CompanionReceiverController(
        identityProvider: () async => serverId,
        approve: (item) async {
          perFileApprovalCalls++;
          return true;
        },
        approveBatch: (m) async {
          batchApprovalCalls++;
          return true;
        },
        replayGuard: CompanionReplayGuard(),
        onReceipt: receipts.add,
        strictPerFileApproval: true,
      );

      final bindPort = await freePort(InternetAddress.loopbackIPv4);
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: bindPort,
        destination: destDir,
      );

      try {
        for (var i = 0; i < 3; i++) {
          await AndroidCompanionTransfer.send(
            host: '127.0.0.1',
            port: receiver.port!,
            identity: clientId,
            tlsServerName: 'localhost',
            item: items[i],
            stagedOriginal: files[i],
            batchManifest: manifest,
          );
        }

        for (var wait = 0; wait < 50 && receipts.length < 3; wait++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        expect(batchApprovalCalls, 0, reason: 'Batch approval must not be called when strict mode is ON');
        expect(perFileApprovalCalls, 3, reason: 'Per-file approval must be called for each file');
        expect(receipts.length, 3);
      } finally {
        await receiver.stop();
        receiver.dispose();
      }
    });

    test('rejection of batch cancels transfer and does not publish files', () async {
      final serverId = await testIdentity('server', 'client');
      final clientId = await testIdentity('client', 'server');

      final session = newCompanionId();
      final content = [1, 2, 3];
      final hash = sha256.convert(content).toString();
      final file = File('${tempDir.path}/stage_rej.jpg')..writeAsBytesSync(content);
      final it = testItem(hash, content.length, session: session, id: 99);

      final manifest = CompanionBatchManifest(
        batchId: newCompanionId(),
        sessionId: session,
        items: [it],
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      final receiver = CompanionReceiverController(
        identityProvider: () async => serverId,
        approve: (item) async => true,
        approveBatch: (m) async => false, // Reject!
        replayGuard: CompanionReplayGuard(),
        strictPerFileApproval: false,
      );

      final bindPort = await freePort(InternetAddress.loopbackIPv4);
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: bindPort,
        destination: destDir,
      );

      try {
        await expectLater(
          AndroidCompanionTransfer.send(
            host: '127.0.0.1',
            port: receiver.port!,
            identity: clientId,
            tlsServerName: 'localhost',
            item: it,
            stagedOriginal: file,
            batchManifest: manifest,
          ),
          throwsA(isA<TransferRejected>()),
        );
        expect(await destDir.list().toList(), isEmpty);
        expect(receiver.currentBatchApproval, isNull);
      } finally {
        await receiver.stop();
        receiver.dispose();
      }
    });

    test('substituting or reordering item in batch throws FormatException and cancels batch', () async {
      final serverId = await testIdentity('server', 'client');
      final clientId = await testIdentity('client', 'server');

      final session = newCompanionId();
      final file1 = File('${tempDir.path}/item1.jpg')..writeAsBytesSync([1]);
      final item1 = testItem(sha256.convert([1]).toString(), 1, session: session, id: 101);
      final item2 = testItem(sha256.convert([2]).toString(), 1, session: session, id: 102);

      final manifest = CompanionBatchManifest(
        batchId: newCompanionId(),
        sessionId: session,
        items: [item1, item2],
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      Object? lastError;
      final receiver = CompanionReceiverController(
        identityProvider: () async => serverId,
        approve: (_) async => true,
        approveBatch: (_) async => true,
        replayGuard: CompanionReplayGuard(),
        onTransferError: (e) => lastError = e,
        strictPerFileApproval: false,
      );

      final bindPort = await freePort(InternetAddress.loopbackIPv4);
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: bindPort,
        destination: destDir,
      );

      try {
        // Send item1 successfully
        await AndroidCompanionTransfer.send(
          host: '127.0.0.1',
          port: receiver.port!,
          identity: clientId,
          tlsServerName: 'localhost',
          item: item1,
          stagedOriginal: file1,
          batchManifest: manifest,
        );

        // Try sending item1 again instead of item2 (substitution / out of order)
        await expectLater(
          AndroidCompanionTransfer.send(
            host: '127.0.0.1',
            port: receiver.port!,
            identity: clientId,
            tlsServerName: 'localhost',
            item: item1,
            stagedOriginal: file1,
            batchManifest: manifest,
          ),
          throwsA(anyOf(isA<FormatException>(), isA<SocketException>())),
        );

        expect(lastError, isA<FormatException>());
        expect(receiver.currentBatchApproval, isNull, reason: 'Batch approval should be cancelled on error');
      } finally {
        await receiver.stop();
        receiver.dispose();
      }
    });
  });
}
