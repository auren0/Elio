import 'dart:io';
import 'dart:ui';

import 'package:elio/core/move/android_move_foundation.dart';
import 'package:elio/core/move/move_receipt.dart';
import 'package:elio/core/move/move_receipt_store.dart';
import 'package:elio/core/move/move_state.dart';
import 'package:elio/features/transfers/android_companion_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/move_expectations.dart';

VerifiedCopyReceipt unsigned({String id = '1', int? expiresAt}) =>
    VerifiedCopyReceipt(
      receiptId: 'rc-$id',
      transferId: 'tx',
      moveOpId: 'op-$id',
      peerFingerprint: 'phone-fp',
      receiverFingerprint: 'pc-fp',
      senderDeviceName: 'Phone',
      sourceUri: 'content://media/external/images/media/$id',
      sourceMediaId: int.parse(id),
      sourceVolume: 'external',
      sourceGeneration: 7,
      sourceName: 'photo$id.jpg',
      sourceSize: 10,
      destinationPath: r'C:\Dest\photo.jpg',
      verifiedBytes: 10,
      destinationSha256: 'a' * 64,
      verifiedAt: 1000,
      operationType: MoveOperationType.move,
      expiresAt: expiresAt ?? DateTime.now().millisecondsSinceEpoch + 100000,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('receipt verification', () {
    late Directory root;
    late AndroidMoveDryRunBackend backend;
    late AndroidMoveCoordinator coordinator;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('elio_receipt_checks_');
      backend = AndroidMoveDryRunBackend();
      coordinator = AndroidMoveCoordinator(
        backend: backend,
        receiptStore: MoveReceiptStore(
          storageFile: File('${root.path}/j.json'),
        ),
      );
    });
    tearDown(() async => root.delete(recursive: true));

    Future<Map<String, MoveState>> run(
      List<VerifiedCopyReceipt> receipts,
      List<SentMoveItem> sent, {
      bool trustedKey = true,
    }) => coordinator.executeBatchMove(
      receipts: receipts,
      sentItems: sent,
      actualPeerFingerprint: 'phone-fp',
      actualReceiverFingerprint: 'pc-fp',
      trustedReceiverCertificatePem: trustedKey
          ? fixtureCertificate('server')
          : null,
      confirmBatchMoveWithUser: (_) async => true,
    );

    Future<void> expectRetained(
      VerifiedCopyReceipt receipt,
      MoveReceiptRejection kind, {
      SentMoveItem? sent,
      bool trustedKey = true,
    }) async {
      final result = await run(
        [receipt],
        [sent ?? sentFor(unsigned())],
        trustedKey: trustedKey,
      );
      expect(result.values, [MoveState.sourceRetained]);
      expect(coordinator.lastRejection, kind);
      expect(coordinator.rejectedName, 'photo1.jpg');
      expect(backend.dryRunLog, isEmpty);
    }

    test('a matching signed receipt is accepted', () async {
      final result = await run(
        [signedBy('server', unsigned())],
        [sentFor(unsigned())],
      );
      expect(result.values, [MoveState.dryRunSuccess]);
      expect(coordinator.lastRejection, isNull);
    });

    test('unsigned receipt', () async {
      await expectRetained(unsigned(), MoveReceiptRejection.unsigned);
    });

    test('empty signature', () async {
      await expectRetained(
        unsigned().copyWith(signature: ''),
        MoveReceiptRejection.unsigned,
      );
    });

    test('signature from another key', () async {
      await expectRetained(
        signedBy('client', unsigned()),
        MoveReceiptRejection.badSignature,
      );
    });

    test('field changed after signing', () async {
      await expectRetained(
        signedBy('server', unsigned()).copyWith(destinationPath: 'other'),
        MoveReceiptRejection.badSignature,
      );
    });

    test('signature that is not base64', () async {
      await expectRetained(
        unsigned().copyWith(signature: '***'),
        MoveReceiptRejection.badSignature,
      );
    });

    test('no trusted key to verify against', () async {
      await expectRetained(
        signedBy('server', unsigned()),
        MoveReceiptRejection.badSignature,
        trustedKey: false,
      );
    });

    // Correctly signed by the paired computer, but not what the phone sent.
    final differences = <String, VerifiedCopyReceipt Function()>{
      'SHA-256': () => unsigned().copyWith(destinationSha256: 'b' * 64),
      'verified size': () => unsigned().copyWith(verifiedBytes: 11),
      'source size': () => unsigned().copyWith(sourceSize: 11),
      'source URI': () => unsigned().copyWith(
        sourceUri: 'content://media/external/images/media/2',
      ),
      'media ID': () => unsigned().copyWith(sourceMediaId: 2),
      'generation': () => unsigned().copyWith(sourceGeneration: 8),
      'Move operation ID': () => unsigned().copyWith(moveOpId: 'op-other'),
    };
    for (final MapEntry(:key, :value) in differences.entries) {
      test('different $key', () async {
        await expectRetained(
          signedBy('server', value()),
          MoveReceiptRejection.mismatch,
        );
      });
    }

    test('expired receipt', () async {
      await expectRetained(
        signedBy('server', unsigned(expiresAt: 1)),
        MoveReceiptRejection.invalid,
      );
    });

    test('one rejected receipt keeps every original of the batch', () async {
      final result = await run(
        [signedBy('server', unsigned()), unsigned(id: '2')],
        [sentFor(unsigned()), sentFor(unsigned(id: '2'))],
      );
      expect(result, {
        'rc-1': MoveState.sourceRetained,
        'rc-2': MoveState.sourceRetained,
      });
      expect(coordinator.rejectedName, 'photo2.jpg');
      expect(backend.dryRunLog, isEmpty);
    });

    test('receipts that do not pair up with the sent files', () async {
      final receipt = signedBy('server', unsigned());
      for (final (receipts, sent) in [
        ([receipt], [sentFor(receipt), sentFor(unsigned(id: '2'))]),
        ([receipt, receipt], [sentFor(receipt), sentFor(unsigned(id: '2'))]),
      ]) {
        final result = await run(receipts, sent);
        expect(result.values, everyElement(MoveState.sourceRetained));
        expect(coordinator.lastRejection, MoveReceiptRejection.mismatch);
        expect(backend.dryRunLog, isEmpty);
      }
    });

    test('the MediaStore bridge receives the values the phone sent', () async {
      const channel = MethodChannel('elio/android_mediastore_move');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {'status': 'user_denied', 'items': <Object>[]};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      // The receipt carries another name; it must not reach the bridge.
      final receipt = signedBy(
        'server',
        unsigned().copyWith(sourceName: 'from-receipt.jpg'),
      );
      await AndroidMoveCoordinator(
        backend: AndroidMediaStoreNativeBackend(),
        receiptStore: MoveReceiptStore(
          storageFile: File('${root.path}/n.json'),
        ),
      ).executeBatchMove(
        receipts: [receipt],
        sentItems: [sentFor(unsigned())],
        actualPeerFingerprint: 'phone-fp',
        trustedReceiverCertificatePem: fixtureCertificate('server'),
        confirmBatchMoveWithUser: (_) async => true,
        checkOnReceiver: (list) async => MoveReceiverCheck(
          statuses: {for (final r in list) r.receiptId: 'ok'},
          release: () async {},
        ),
        isDryRun: false,
      );
      expect((calls.single.arguments as Map)['items'], [
        {
          'moveOpId': 'op-1',
          'uri': 'content://media/external/images/media/1',
          'mediaId': 1,
          'name': 'photo1.jpg',
          'size': 10,
          'generation': 7,
        },
      ]);
    });

    test('every rejection has a Russian message naming the file', () {
      final russian = AppLocalizations(const Locale('ru'));
      for (final kind in MoveReceiptRejection.values) {
        final text = russian.format(moveRejectionTemplate(kind), {
          'name': 'photo1.jpg',
        });
        expect(text, contains('photo1.jpg'));
        expect(text, contains('остались на телефоне'));
      }
    });
  });
}
