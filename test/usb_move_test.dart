import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:elio/core/usb/source_deletion_capability.dart';
import 'package:elio/core/usb/usb_importer.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/usb_move.dart';
import 'package:flutter_test/flutter_test.dart';

const device = UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Test');
const photo = UsbMedia(
  id: 'object',
  persistentId: 'persistent',
  name: 'photo.jpg',
  size: 3,
  video: false,
);
final hash = sha256.convert([1, 2, 3]).toString();

UsbMoveSource source(
  UsbMedia item, {
  String deviceId = 'phone',
  String stableDeviceId = 'serial',
  String sessionId = 'session',
  String? objectId,
  String? persistentId,
  String? digest,
  UsbMoveObjectKind? kind,
  SourceDeletionCapability deletionCapability =
      SourceDeletionCapability.reportedAvailable,
}) => UsbMoveSource(
  deviceId: deviceId,
  stableDeviceId: stableDeviceId,
  sessionId: sessionId,
  objectId: objectId ?? item.id,
  persistentId: persistentId ?? item.persistentId!,
  name: item.name,
  size: item.size!,
  modified: item.modified,
  sha256: digest ?? hash,
  kind:
      kind ?? (item.video ? UsbMoveObjectKind.video : UsbMoveObjectKind.photo),
  deletionCapability: deletionCapability,
);

class MoveMock implements UsbValidatedMoveTransport {
  @override
  UsbMoveValidation? moveValidation = const UsbMoveValidation(
    deviceId: 'phone',
    stableDeviceId: 'serial',
    providerVersion: 'MOCK ONLY',
    disposableTestEvidence: 'mock authorization and disposable fixture',
    sessionId: 'session',
  );
  @override
  String moveProviderVersion = 'MOCK ONLY';
  SourceDeletionCapability capability =
      SourceDeletionCapability.reportedAvailable;
  final deleted = <UsbMoveSource>[];
  int reads = 0, inspections = 0, absenceChecks = 0;
  bool failCopy = false, failSecondRead = false, absent = true;
  UsbDeleteResult deletion = UsbDeleteResult.deleted;
  Object? deletionError;
  UsbMoveSource Function(UsbMedia item, int call)? inspect;
  void Function()? onDelete;
  Object? absenceError;
  UsbMoveAbsence Function(UsbMoveSource)? absence;
  void Function()? beforeIssue;
  @override
  Future<List<UsbDevice>> devices() async => [device];
  @override
  Stream<UsbMedia> media(UsbDevice device) => Stream.value(photo);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) async* {
    reads++;
    if (failCopy || (failSecondRead && reads == 2) || item.id == 'bad') {
      throw const FileSystemException('disconnected');
    }
    yield [1, 2, 3];
  }

  @override
  Future<SourceDeletionCapability> sourceDeletionCapability(
    UsbDevice device,
  ) async => capability;
  @override
  Future<UsbMoveSource> inspectSource(UsbDevice device, UsbMedia item) async =>
      inspect?.call(item, ++inspections) ?? source(item);
  @override
  Future<UsbDeleteResult> deleteExact(
    UsbMoveSource expected, {
    required UsbImportCancellation cancellation,
  }) async {
    beforeIssue?.call();
    cancellation.check();
    deleted.add(expected); // This mock never touches a device or source file.
    onDelete?.call();
    if (deletionError != null) throw deletionError!;
    return deletion;
  }

  @override
  Future<UsbMoveAbsence> verifyAbsent(UsbMoveSource expected) async {
    absenceChecks++;
    if (absenceError != null) throw absenceError!;
    return absence?.call(expected) ??
        UsbMoveAbsence(
          expected,
          absent ? UsbAbsenceState.absent : UsbAbsenceState.present,
        );
  }
}

void main() {
  late Directory destination;
  late MoveMock provider;
  late UsbImportCancellation cancellation;
  var confirmations = 0;
  setUp(() async {
    destination = await Directory.systemTemp.createTemp('elio_move_mock_');
    provider = MoveMock();
    cancellation = UsbImportCancellation();
    confirmations = 0;
  });
  tearDown(() async => destination.delete(recursive: true));
  Future<UsbMoveResult> move({
    bool selected = true,
    bool confirmed = true,
    Future<bool> Function(UsbCopyResult copy)? confirm,
  }) => UsbMoveCoordinator(provider).moveOne(
    device: device,
    item: photo,
    destination: destination,
    cancellation: cancellation,
    moveSelected: selected,
    confirmRemoval: (copy) async {
      confirmations++;
      return confirm == null ? confirmed : confirm(copy);
    },
  );

  test('verified copy then authorized exact deletion and confirmed absence (mock only)', () async {
    final result = await move();
    expect(result.outcome, UsbMoveOutcome.moved);
    expect(await result.copy!.file.readAsBytes(), [1, 2, 3]);
    expect(result.copy!.sourceVerified, isTrue);
    expect(provider.deleted.single.persistentId, photo.persistentId);
    expect(provider.deleted.single.sha256, result.copy!.sha256);
    expect(provider.absenceChecks, 1);
    expect(confirmations, 1);
  });
  test(
    'explicit Move selection and removal confirmation are separate gates',
    () async {
      expect((await move(selected: false)).outcome, UsbMoveOutcome.blocked);
      expect(provider.reads, 0);
      final result = await move(confirmed: false);
      expect(result.outcome, UsbMoveOutcome.copiedSourceRetained);
      expect(await result.copy!.file.exists(), isTrue);
      expect(provider.deleted, isEmpty);
    },
  );
  for (final capability in [
    SourceDeletionCapability.unsupported,
    SourceDeletionCapability.unverified,
  ]) {
    test('missing capability $capability prevents deletion', () async {
      provider.capability = capability;
      expect((await move()).outcome, UsbMoveOutcome.blocked);
      expect(provider.reads, 0);
      expect(provider.deleted, isEmpty);
    });
  }
  test(
    'a capability flag without disposable-media validation never enables Move',
    () async {
      provider.moveValidation = null;
      expect((await move()).outcome, UsbMoveOutcome.blocked);
      expect(provider.deleted, isEmpty);
      expect(provider.reads, 0);
    },
  );
  test(
    'failed or inconclusive copy verification prevents any deletion',
    () async {
      provider.failCopy = true;
      expect((await move()).outcome, UsbMoveOutcome.copyFailed);
      expect(provider.deleted, isEmpty);
      provider.failCopy = false;
      provider.reads = 0;
      provider.failSecondRead = true;
      final result = await move();
      expect(result.outcome, UsbMoveOutcome.copiedSourceRetained);
      expect(result.copy!.sourceVerified, isFalse);
      expect(confirmations, 0);
      expect(provider.deleted, isEmpty);
    },
  );
  test('a changed destination copy prevents deletion', () async {
    final result = await move(
      confirm: (copy) async {
        await copy.file.writeAsBytes([3, 2, 1]);
        return true;
      },
    );
    expect(result.outcome, UsbMoveOutcome.copiedSourceRetained);
    expect(provider.deleted, isEmpty);
  });
  for (final mismatch in [
    'device',
    'serial',
    'session',
    'object',
    'persistent',
    'hash',
    'disconnect',
  ]) {
    test(
      '$mismatch changes before removal preserve the verified copy',
      () async {
        provider.inspect = (item, call) {
          if (call == 1) return source(item);
          if (mismatch == 'disconnect') {
            throw const FileSystemException('disconnected');
          }
          return source(
            item,
            deviceId: mismatch == 'device' ? 'other' : 'phone',
            stableDeviceId: mismatch == 'serial' ? 'other' : 'serial',
            sessionId: mismatch == 'session' ? 'reconnected' : 'session',
            objectId: mismatch == 'object' ? 'reused' : null,
            persistentId: mismatch == 'persistent' ? 'reused' : null,
            digest: mismatch == 'hash' ? '0' * 64 : null,
          );
        };
        final result = await move();
        expect(result.outcome, UsbMoveOutcome.copiedSourceRetained);
        expect(await result.copy!.file.readAsBytes(), [1, 2, 3]);
        expect(provider.deleted, isEmpty);
      },
    );
  }
  test('initial device mismatch prevents copying and deletion', () async {
    provider.inspect = (item, _) => source(item, stableDeviceId: 'other');
    expect((await move()).outcome, UsbMoveOutcome.blocked);
    expect(provider.reads, 0);
    expect(provider.deleted, isEmpty);
  });
  for (final capability in SourceDeletionCapability.values) {
    test(
      'Android exact-object capability $capability is separate from generic command support',
      () async {
        provider.inspect = (item, _) =>
            source(item, deletionCapability: capability);
        final result = await move();
        expect(
          result.outcome,
          capability == SourceDeletionCapability.reportedAvailable
              ? UsbMoveOutcome.moved
              : UsbMoveOutcome.blocked,
        );
        expect(
          provider.deleted.length,
          capability == SourceDeletionCapability.reportedAvailable ? 1 : 0,
        );
      },
    );
  }
  for (final kind in [
    UsbMoveObjectKind.container,
    UsbMoveObjectKind.unknown,
    UsbMoveObjectKind.video,
  ]) {
    test('$kind cannot authorize deleting a photo object', () async {
      provider.inspect = (item, _) => source(item, kind: kind);
      expect((await move()).outcome, UsbMoveOutcome.blocked);
      expect(provider.deleted, isEmpty);
      expect(provider.reads, 0);
    });
  }
  test('initial session must match disposable validation session', () async {
    provider.inspect = (item, _) => source(item, sessionId: 'reconnected');
    expect((await move()).outcome, UsbMoveOutcome.blocked);
    expect(provider.deleted, isEmpty);
  });
  test('executing adapter version must match recorded validation', () async {
    provider.moveProviderVersion = 'different version';
    expect((await move()).outcome, UsbMoveOutcome.blocked);
    expect(provider.reads, 0);
    expect(provider.deleted, isEmpty);
  });
  test('changed adapter version after copying retains source', () async {
    final result = await move(
      confirm: (_) async {
        provider.moveProviderVersion = 'updated';
        return true;
      },
    );
    expect(result.outcome, UsbMoveOutcome.copiedSourceRetained);
    expect(provider.deleted, isEmpty);
    expect(await result.copy!.file.exists(), isTrue);
  });
  test(
    'revoked per-object permission before deletion retains source',
    () async {
      provider.inspect = (item, call) => source(
        item,
        deletionCapability: call == 1
            ? SourceDeletionCapability.reportedAvailable
            : SourceDeletionCapability.unsupported,
      );
      expect((await move()).outcome, UsbMoveOutcome.copiedSourceRetained);
      expect(provider.deleted, isEmpty);
    },
  );
  for (final problem in [
    'session',
    'device',
    'persistent',
    'unknown',
    'exception',
  ]) {
    test('absence $problem cannot claim Moved or trigger retry', () async {
      if (problem == 'exception') {
        provider.absenceError = StateError('disconnected');
      }
      provider.absence = (_) => UsbMoveAbsence(
        source(
          photo,
          sessionId: problem == 'session' ? 'other' : 'session',
          stableDeviceId: problem == 'device' ? 'other' : 'serial',
          persistentId: problem == 'persistent' ? 'other' : null,
        ),
        problem == 'unknown' ? UsbAbsenceState.unknown : UsbAbsenceState.absent,
      );
      final result = await move();
      expect(result.outcome, UsbMoveOutcome.deleteUnverified);
      expect(provider.deleted.length, 1);
      expect(provider.absenceChecks, 1);
      expect(await result.copy!.file.exists(), isTrue);
    });
  }
  test('adapter checks cancellation at the irreversible issue boundary', () async {
    provider.beforeIssue = cancellation.cancel;
    final result = await move();
    // Coordinator cannot assume whether the command was issued by a transport
    // that threw; retain the destination and conservatively report uncertainty.
    expect(result.outcome, UsbMoveOutcome.deleteUnverified);
    expect(provider.deleted, isEmpty);
    expect(await result.copy!.file.exists(), isTrue);
  });
  test('cancellation after issue finishes absence verification', () async {
    provider.onDelete = cancellation.cancel;
    final result = await move();
    expect(result.outcome, UsbMoveOutcome.moved);
    expect(provider.deleted.length, 1);
    expect(provider.absenceChecks, 1);
  });
  test('different coordinators cannot race one device session', () async {
    final confirmation = Completer<bool>();
    final entered = Completer<void>();
    final first = move(
      confirm: (_) {
        entered.complete();
        return confirmation.future;
      },
    );
    await entered.future;
    expect((await move()).outcome, UsbMoveOutcome.blocked);
    confirmation.complete(true);
    expect((await first).outcome, UsbMoveOutcome.moved);
    expect(provider.deleted.length, 1);
  });
  test(
    'batch skips duplicate persistent identities without extra deletion',
    () async {
      final results = await UsbMoveCoordinator(provider).moveBatch(
        device: device,
        items: [photo, photo],
        destination: destination,
        cancellation: cancellation,
        moveSelected: true,
        confirmRemoval: (_, _) async => true,
      );
      expect(results.map((r) => r.outcome), [
        UsbMoveOutcome.moved,
        UsbMoveOutcome.skipped,
      ]);
      expect(provider.deleted.length, 1);
      expect(provider.reads, 2);
    },
  );
  test(
    'deletion rejection retains destination and reports separate failure',
    () async {
      provider.deletion = UsbDeleteResult.rejected;
      final result = await move();
      expect(result.outcome, UsbMoveOutcome.deleteFailed);
      expect(provider.deleted.length, 1);
      expect(await result.copy!.file.exists(), isTrue);
    },
  );
  for (final uncertain in ['receipt', 'exception', 'still present']) {
    test(
      'ambiguous deletion $uncertain never retries or claims Moved',
      () async {
        if (uncertain == 'receipt') {
          provider.deletion = UsbDeleteResult.uncertain;
        }
        if (uncertain == 'exception') {
          provider.deletionError = StateError('response lost');
        }
        if (uncertain == 'still present') provider.absent = false;
        final result = await move();
        expect(result.outcome, UsbMoveOutcome.deleteUnverified);
        expect(provider.deleted.length, 1);
        expect(await result.copy!.file.exists(), isTrue);
      },
    );
  }
  test('cancellation before copying or before removal never deletes', () async {
    cancellation.cancel();
    expect((await move()).outcome, UsbMoveOutcome.cancelled);
    expect(provider.reads, 0);
    cancellation = UsbImportCancellation();
    final result = await move(
      confirm: (_) async {
        cancellation.cancel();
        return true;
      },
    );
    expect(result.outcome, UsbMoveOutcome.cancelled);
    expect(await result.copy!.file.exists(), isTrue);
    expect(provider.deleted, isEmpty);
  });
  test(
    'partial batch deletes only successfully verified selected objects',
    () async {
      const bad = UsbMedia(
        id: 'bad',
        persistentId: 'bad-puid',
        name: 'bad.jpg',
        size: 3,
        video: false,
      );
      const third = UsbMedia(
        id: 'third',
        persistentId: 'third-puid',
        name: 'third.jpg',
        size: 3,
        video: false,
      );
      final results = await UsbMoveCoordinator(provider).moveBatch(
        device: device,
        items: [photo, bad, third],
        destination: destination,
        cancellation: cancellation,
        moveSelected: true,
        confirmRemoval: (_, _) async => true,
      );
      expect(results.map((e) => e.outcome), [
        UsbMoveOutcome.moved,
        UsbMoveOutcome.copyFailed,
        UsbMoveOutcome.moved,
      ]);
      expect(provider.deleted.map((e) => e.objectId), [photo.id, third.id]);
    },
  );
  test(
    'uncertain deletion stops the batch and retains the copied file',
    () async {
      provider.deletion = UsbDeleteResult.uncertain;
      final results = await UsbMoveCoordinator(provider).moveBatch(
        device: device,
        items: [photo, photo],
        destination: destination,
        cancellation: cancellation,
        moveSelected: true,
        confirmRemoval: (_, _) async => true,
      );
      expect(results.length, 1);
      expect(provider.deleted.length, 1);
    },
  );
  test('capability query failures are unknown, never proof of unsupported deletion', () {
    expect(
      parseSourceDeletionCapability(null),
      SourceDeletionCapability.unverified,
    );
    expect(
      parseSourceDeletionCapability('true'),
      SourceDeletionCapability.unverified,
    );
    expect(
      parseSourceDeletionCapability(true),
      SourceDeletionCapability.reportedAvailable,
    );
    expect(
      parseSourceDeletionCapability(false),
      SourceDeletionCapability.unsupported,
    );
  });
  test('real Windows adapter has no validated deletion transport', () {
    final UsbMediaProvider real = WindowsUsbMediaProvider();
    expect(real, isNot(isA<UsbValidatedMoveTransport>()));
  });
  test(
    'cancellation after the first removal stops the remaining batch',
    () async {
      provider.onDelete = cancellation.cancel;
      const next = UsbMedia(
        id: 'next',
        persistentId: 'next-puid',
        name: 'next.jpg',
        size: 3,
        video: false,
      );
      final results = await UsbMoveCoordinator(provider).moveBatch(
        device: device,
        items: [photo, next],
        destination: destination,
        cancellation: cancellation,
        moveSelected: true,
        confirmRemoval: (_, _) async => true,
      );
      expect(results.map((r) => r.outcome), [UsbMoveOutcome.moved]);
      expect(provider.deleted.map((r) => r.persistentId), [photo.persistentId]);
      expect(provider.absenceChecks, 1);
    },
  );
  test('invalidated validation after deletion cannot claim Moved', () async {
    provider.onDelete = () => provider.moveValidation = null;
    final result = await move();
    expect(result.outcome, UsbMoveOutcome.deleteUnverified);
    expect(provider.deleted.length, 1);
    expect(await result.copy!.file.exists(), isTrue);
  });
}
