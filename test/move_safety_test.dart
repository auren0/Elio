import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:elio/core/move/android_move_foundation.dart';
import 'package:elio/core/move/move_receipt.dart';
import 'package:elio/core/move/move_receipt_store.dart';
import 'package:elio/core/move/move_state.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_receiver.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> _fixture(String name) =>
    File('test/fixtures/tls/$name').readAsBytes();

String _fp(String pem) => sha256
    .convert(base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
    .toString();

Future<TransferIdentity> _identity(String role, String peer) async {
  final cert = utf8.decode(await _fixture('$role.pem'));
  return TransferIdentity(
    certificate: await _fixture('$role.pem'),
    privateKey: await _fixture('$role.key'),
    trustedCa: await _fixture('ca.pem'),
    peerSha256: _fp(utf8.decode(await _fixture('$peer.pem'))),
    privateKeyPem: utf8.decode(await _fixture('$role.key')),
    certificatePem: cert,
    ownFingerprint: _fp(cert),
  );
}

/// Stands in for MediaStore: records what reached the "system dialog".
class _FakeTrash implements AndroidMoveBackend {
  _FakeTrash({this.deny = false});
  final bool deny;
  final dispatched = <List<SentMoveItem>>[];
  final status = <String, AndroidMoveItemStatus>{};
  Future<void> Function()? duringDialog;

  @override
  Future<AndroidMoveBatchExecutionResult> requestBatchDeletion({
    required List<SentMoveItem> items,
    required bool isDryRun,
  }) async {
    dispatched.add(items);
    await duringDialog?.call();
    if (deny) {
      return const AndroidMoveBatchExecutionResult(
        status: AndroidMoveBatchStatus.userDenied,
        items: [],
      );
    }
    return AndroidMoveBatchExecutionResult(
      status: AndroidMoveBatchStatus.completed,
      items: [
        for (final i in items)
          AndroidMoveItemResult(
            moveOpId: i.moveOpId,
            uri: i.sourceUri,
            outcome: AndroidMoveItemOutcome.trashed,
            isTrashed: true,
          ),
      ],
    );
  }

  @override
  Future<AndroidMoveItemStatus> queryItemStatus(String uri, int mediaId) async =>
      status[uri] ??
      const AndroidMoveItemStatus(
        outcome: AndroidMoveItemOutcome.uncertain,
        isTrashed: false,
      );

  @override
  Future<AndroidMoveCapability> checkCapability() => throw UnimplementedError();
  @override
  Future<AndroidMoveExecutionResult> requestDeletion({
    required SentMoveItem item,
    required bool isDryRun,
  }) => throw UnimplementedError();
  @override
  Future<bool> verifyAbsence(String contentUri) => throw UnimplementedError();
}

void main() {
  late Directory root, destination;
  late TransferIdentity server, phone;
  late String serverPem;
  late CompanionReceiverController receiver;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('elio_move_safety_');
    destination = await Directory('${root.path}/pc').create();
    server = await _identity('server', 'client');
    phone = await _identity('client', 'server');
    serverPem = utf8.decode(await _fixture('server.pem'));
    receiver = CompanionReceiverController(
      identityProvider: () async => server,
      approve: (_) async => true,
      replayGuard: CompanionReplayGuard(),
    );
    expect(
      await receiver.start(
        bindAddress: InternetAddress.loopbackIPv4,
        port: 0,
        destination: destination,
      ),
      isTrue,
    );
  });

  tearDown(() async {
    await receiver.stop();
    receiver.dispose();
    if (await root.exists()) await root.delete(recursive: true);
  });

  var counter = 0;
  Future<({VerifiedCopyReceipt receipt, SentMoveItem sent, File original})>
  copyForMove(String name) async {
    final n = ++counter;
    final original = File('${root.path}/$name');
    final bytes = List<int>.generate(4000 + n, (i) => (i * 13 + n) % 251);
    await original.writeAsBytes(bytes);
    final hash = sha256.convert(bytes).toString();
    final item = CompanionItem(
      sessionId: newCompanionId(),
      itemId: newCompanionId(),
      uri: 'content://media/external/images/media/$n',
      volume: 'external',
      mediaId: n,
      generation: 3,
      storeVersion: 'v1',
      name: name,
      mimeType: 'image/jpeg',
      size: bytes.length,
      androidApi: 34,
      sha256: hash,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 600000,
    );
    final moveOpId = 'op-${newCompanionId()}';
    final receipt = await AndroidCompanionTransfer.send(
      host: '127.0.0.1',
      port: receiver.port!,
      identity: phone,
      tlsServerName: 'localhost',
      item: item,
      stagedOriginal: original,
      isMove: true,
      moveOpId: moveOpId,
    );
    // The receiver records the receipt once its connection has finished.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return (
      receipt: receipt!,
      sent: SentMoveItem(
        moveOpId: moveOpId,
        sourceUri: item.uri,
        mediaId: item.mediaId,
        name: name,
        size: item.size,
        generation: item.generation,
        sha256: hash,
      ),
      original: original,
    );
  }

  Future<MoveReceiverCheck> Function(List<VerifiedCopyReceipt>) checkAt(
    int port,
  ) => (list) async {
    final session = await AndroidCompanionTransfer.checkForMove(
      host: '127.0.0.1',
      port: port,
      identity: phone,
      tlsServerName: 'localhost',
      receipts: list,
    );
    return MoveReceiverCheck(
      statuses: session.statuses,
      release: session.release,
    );
  };

  Future<Map<String, MoveState>> move(
    AndroidMoveCoordinator coordinator,
    List<({VerifiedCopyReceipt receipt, SentMoveItem sent, File original})>
    copies, {
    int? port,
  }) => coordinator.executeBatchMove(
    receipts: [for (final c in copies) c.receipt],
    sentItems: [for (final c in copies) c.sent],
    actualPeerFingerprint: phone.ownFingerprint!,
    trustedReceiverCertificatePem: serverPem,
    confirmBatchMoveWithUser: (_) async => true,
    checkOnReceiver: checkAt(port ?? receiver.port!),
    isDryRun: false,
  );

  AndroidMoveCoordinator coordinatorWith(_FakeTrash trash) =>
      AndroidMoveCoordinator(
        backend: trash,
        receiptStore: MoveReceiptStore(
          storageFile: File('${root.path}/phone/move_journal.json'),
        ),
      );

  test('intact copies are locked on the PC through the Trash dialog, then released', () async {
    final a = await copyForMove('a.jpg');
    final b = await copyForMove('b.jpg');
    final trash = _FakeTrash();
    trash.duringDialog = () async {
      for (final copy in [a, b]) {
        final file = File(copy.receipt.destinationPath);
        if (Platform.isWindows) {
          await expectLater(file.delete(), throwsA(isA<FileSystemException>()));
          await expectLater(
            file.writeAsString('tampered', mode: FileMode.append),
            throwsA(isA<FileSystemException>()),
          );
        }
        expect(await file.exists(), isTrue);
      }
    };
    final results = await move(coordinatorWith(trash), [a, b]);
    expect(results.values, everyElement(MoveState.moved));
    expect(trash.dispatched.single, hasLength(2));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // Released: the PC user can manage the copies again.
    await File(a.receipt.destinationPath).delete();
  });

  for (final (label, damage, status) in [
    (
      'copy deleted on the PC',
      (File f) => f.delete(),
      'missing',
    ),
    (
      'copy changed on the PC',
      (File f) => f.writeAsString('edited', mode: FileMode.append),
      'changed',
    ),
  ]) {
    test('$label: Move stops before the Trash dialog, every original stays', () async {
      final a = await copyForMove('keep.jpg');
      final b = await copyForMove('damaged.jpg');
      await damage(File(b.receipt.destinationPath));
      final trash = _FakeTrash();
      final coordinator = coordinatorWith(trash);
      final results = await move(coordinator, [a, b]);
      expect(results.values, everyElement(MoveState.sourceRetained));
      expect(trash.dispatched, isEmpty);
      expect(coordinator.lastReceiverCheckFailure?.status, status);
      expect(coordinator.lastReceiverCheckFailure?.name, 'damaged.jpg');
      expect(await a.original.exists(), isTrue);
      expect(await b.original.exists(), isTrue);
      // The intact copy is not left locked.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await File(a.receipt.destinationPath).delete();
    });
  }

  test('PC restarted since the copy (receipt unknown): Move refused', () async {
    final a = await copyForMove('a.jpg');
    final fresh = CompanionReceiverController(
      identityProvider: () async => server,
      approve: (_) async => true,
      replayGuard: CompanionReplayGuard(),
    );
    await fresh.start(
      bindAddress: InternetAddress.loopbackIPv4,
      port: 0,
      destination: destination,
    );
    addTearDown(() async {
      await fresh.stop();
      fresh.dispose();
    });
    final trash = _FakeTrash();
    final coordinator = coordinatorWith(trash);
    final results = await move(coordinator, [a], port: fresh.port);
    expect(results.values.single, MoveState.sourceRetained);
    expect(coordinator.lastReceiverCheckFailure?.status, 'unknown');
    expect(trash.dispatched, isEmpty);
  });

  test('PC unreachable or an old Elio that closes the connection: Move refused', () async {
    final a = await copyForMove('a.jpg');
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final closedPort = closed.port;
    await closed.close();
    final old = await AndroidCompanionTransfer.bind(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      identity: server,
    );
    addTearDown(old.close);
    old.listen((socket) async {
      socket.add(List<int>.filled(32, 1));
      await socket.flush();
      await socket.first; // header arrives; old receiver cannot parse it
      socket.destroy();
    });
    for (final port in [closedPort, old.port]) {
      final trash = _FakeTrash();
      final coordinator = coordinatorWith(trash);
      final results = await move(coordinator, [a], port: port);
      expect(results.values.single, MoveState.sourceRetained);
      expect(coordinator.lastReceiverCheckFailure?.status, 'unreachable');
      expect(trash.dispatched, isEmpty);
    }
  });

  test('user denies the system Trash dialog: originals kept, PC copies released', () async {
    final a = await copyForMove('a.jpg');
    final trash = _FakeTrash(deny: true);
    final results = await move(coordinatorWith(trash), [a]);
    expect(results.values.single, MoveState.sourceRetained);
    expect(trash.dispatched, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await File(a.receipt.destinationPath).delete();
  });

  test('phone vanishes during the hold: the PC releases the copies', () async {
    final a = await copyForMove('a.jpg');
    final session = await AndroidCompanionTransfer.checkForMove(
      host: '127.0.0.1',
      port: receiver.port!,
      identity: phone,
      tlsServerName: 'localhost',
      receipts: [a.receipt],
    );
    expect(session.allOk, isTrue);
    final copy = File(a.receipt.destinationPath);
    if (Platform.isWindows) {
      await expectLater(copy.delete(), throwsA(isA<FileSystemException>()));
    }
    session.dropWithoutRelease();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await copy.delete();
  });

  test('PC signs nothing for a plain Copy; signature stays mandatory for Move', () async {
    final original = File('${root.path}/copy.jpg');
    final bytes = List<int>.generate(100, (i) => i);
    await original.writeAsBytes(bytes);
    final receipt = await AndroidCompanionTransfer.send(
      host: '127.0.0.1',
      port: receiver.port!,
      identity: phone,
      tlsServerName: 'localhost',
      item: CompanionItem(
        sessionId: newCompanionId(),
        itemId: newCompanionId(),
        uri: 'content://media/external/images/media/9',
        volume: 'external',
        mediaId: 9,
        generation: 1,
        storeVersion: 'v1',
        name: 'copy.jpg',
        mimeType: 'image/jpeg',
        size: bytes.length,
        androidApi: 34,
        sha256: sha256.convert(bytes).toString(),
        expiresAt: DateTime.now().millisecondsSinceEpoch + 600000,
      ),
      stagedOriginal: original,
    );
    expect(receipt, isNull);
    final a = await copyForMove('a.jpg');
    final unsigned = a.receipt.copyWith(signature: '');
    final trash = _FakeTrash();
    final coordinator = coordinatorWith(trash);
    final results = await coordinator.executeBatchMove(
      receipts: [unsigned],
      sentItems: [a.sent],
      actualPeerFingerprint: phone.ownFingerprint!,
      trustedReceiverCertificatePem: serverPem,
      confirmBatchMoveWithUser: (_) async => true,
      checkOnReceiver: checkAt(receiver.port!),
      isDryRun: false,
    );
    expect(results.values.single, MoveState.sourceRetained);
    expect(coordinator.lastRejection, MoveReceiptRejection.unsigned);
    expect(trash.dispatched, isEmpty);
  });

  group('journal survives a restart', () {
    test('interrupted mid-Move: reconciliation asks MediaStore and never re-requests', () async {
      final journal = File('${root.path}/phone/move_journal.json');
      final copies = [
        await copyForMove('requested.jpg'),
        await copyForMove('authorized.jpg'),
        await copyForMove('pending.jpg'),
      ];
      // Before the "crash": three receipts at different stages.
      final before = MoveReceiptStore(storageFile: journal);
      for (final c in copies) {
        await before.recordReceipt(c.receipt);
      }
      await before.authorizeDeletion(copies[0].receipt.receiptId, reverifyLocalFile: false);
      await before.updateState(copies[0].receipt.receiptId, MoveState.deletionRequested);
      await before.authorizeDeletion(copies[1].receipt.receiptId, reverifyLocalFile: false);

      // After restart: a new store reads the same file.
      final after = MoveReceiptStore(storageFile: journal);
      await after.init();
      expect(after.getUnfinishedEntries(), hasLength(3));
      final trash = _FakeTrash()
        ..status[copies[0].sent.sourceUri] = const AndroidMoveItemStatus(
          outcome: AndroidMoveItemOutcome.trashed,
          isTrashed: true,
        )
        ..status[copies[1].sent.sourceUri] = const AndroidMoveItemStatus(
          outcome: AndroidMoveItemOutcome.active,
          isTrashed: false,
        );
      final summary = await AndroidMoveCoordinator(
        backend: trash,
        receiptStore: after,
      ).reconcileAll(isDryRun: false);
      expect(summary.trashed, ['requested.jpg']);
      expect(summary.retained, unorderedEquals(['authorized.jpg', 'pending.jpg']));
      expect(trash.dispatched, isEmpty);
      // The verdict is persisted too.
      final again = MoveReceiptStore(storageFile: journal);
      await again.init();
      expect(again.getUnfinishedEntries(), isEmpty);
    });

    test('a journal that cannot be written stops the Move before the Trash dialog', () async {
      final blocker = File('${root.path}/not_a_dir');
      await blocker.writeAsString('x');
      final a = await copyForMove('a.jpg');
      final trash = _FakeTrash();
      final coordinator = AndroidMoveCoordinator(
        backend: trash,
        receiptStore: MoveReceiptStore(
          storageFile: File('${blocker.path}/move_journal.json'),
        ),
      );
      await expectLater(move(coordinator, [a]), throwsA(isA<MoveJournalException>()));
      expect(trash.dispatched, isEmpty);
    });

    test('an unreadable journal is kept aside, not silently dropped', () async {
      final journal = File('${root.path}/phone/move_journal.json');
      await journal.parent.create(recursive: true);
      await journal.writeAsString('{not json');
      final store = MoveReceiptStore(storageFile: journal);
      await store.init();
      expect(store.corruptJournalBackup, isNotNull);
      expect(await store.corruptJournalBackup!.readAsString(), '{not json');
      expect(store.entries, isEmpty);
    });
  });
}
