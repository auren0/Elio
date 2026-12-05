import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:elio/core/usb/android_move_adapter.dart';
import 'package:elio/core/usb/source_deletion_capability.dart';
import 'package:elio/core/usb/usb_importer.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/usb_move.dart';
import 'package:flutter_test/flutter_test.dart';

const device = UsbDevice(
  id: 'android',
  name: 'Synthetic Android',
  manufacturer: 'Test',
);
const item = UsbMedia(
  id: 'object',
  persistentId: 'puid',
  name: 'photo.jpg',
  size: 3,
  video: false,
);
final digest = sha256.convert([1, 2, 3]).toString();

class SyntheticCopy implements UsbMediaProvider {
  bool corruptSecondRead = false;
  int reads = 0;
  @override
  Future<List<UsbDevice>> devices() async => [device];
  @override
  Stream<UsbMedia> media(UsbDevice device) => Stream.value(item);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) async* {
    reads++;
    yield corruptSecondRead && reads == 2 ? [3, 2, 1] : [1, 2, 3];
  }
}

class SyntheticSession implements AndroidMoveNativeSession {
  @override
  UsbMoveValidation? validation = const UsbMoveValidation(
    deviceId: 'android',
    stableDeviceId: 'serial',
    providerVersion: 'synthetic-v1',
    disposableTestEvidence: 'synthetic objects only',
    sessionId: 'session',
  );
  @override
  String version = 'synthetic-v1';
  @override
  bool connected = true;
  SourceDeletionCapability reported =
      SourceDeletionCapability.reportedAvailable;
  UsbDeleteResult deletion = UsbDeleteResult.deleted;
  UsbAbsenceState state = UsbAbsenceState.absent;
  int inspections = 0, deletes = 0;
  UsbMoveSource Function(int)? observation;

  UsbMoveSource source({
    String objectId = 'object',
    String sessionId = 'session',
    int size = 3,
    String? hash,
    SourceDeletionCapability permission =
        SourceDeletionCapability.reportedAvailable,
  }) => UsbMoveSource(
    deviceId: 'android',
    stableDeviceId: 'serial',
    sessionId: sessionId,
    objectId: objectId,
    persistentId: 'puid',
    name: 'photo.jpg',
    size: size,
    modified: null,
    sha256: hash ?? digest,
    kind: UsbMoveObjectKind.photo,
    deletionCapability: permission,
  );

  @override
  Future<SourceDeletionCapability> capability(UsbDevice device) async =>
      reported;
  @override
  Future<UsbMoveSource> inspect(UsbDevice device, UsbMedia item) async =>
      observation?.call(++inspections) ?? source();
  @override
  Future<UsbDeleteResult> deleteOne(
    UsbMoveSource expected, {
    required UsbImportCancellation cancellation,
  }) async {
    cancellation.check();
    deletes++;
    return deletion;
  }

  @override
  Future<UsbMoveAbsence> absence(UsbMoveSource expected) async =>
      UsbMoveAbsence(expected, state);
}

void main() {
  late Directory destination;
  late SyntheticCopy copy;
  late SyntheticSession session;
  late AndroidMoveAdapter adapter;
  late UsbImportCancellation cancellation;

  setUp(() async {
    destination = await Directory.systemTemp.createTemp('elio_android_move_');
    copy = SyntheticCopy();
    session = SyntheticSession();
    adapter = AndroidMoveAdapter(copyProvider: copy, session: session);
    cancellation = UsbImportCancellation();
  });
  tearDown(() async => destination.delete(recursive: true));

  Future<UsbMoveResult> move({bool selected = true, bool confirmed = true}) =>
      UsbMoveCoordinator(adapter).moveOne(
        device: device,
        item: item,
        destination: destination,
        cancellation: cancellation,
        moveSelected: selected,
        confirmRemoval: (_) async => confirmed,
      );

  test(
    'synthetic session integrates with verified Copy and absence receipt',
    () async {
      final result = await move();
      expect(result.outcome, UsbMoveOutcome.moved);
      expect(result.copy!.sourceVerified, isTrue);
      expect(await result.copy!.file.readAsBytes(), [1, 2, 3]);
      expect(session.deletes, 1);
    },
  );

  test(
    'unselected, unconfirmed and unavailable permission never delete',
    () async {
      expect((await move(selected: false)).outcome, UsbMoveOutcome.blocked);
      expect(
        (await move(confirmed: false)).outcome,
        UsbMoveOutcome.copiedSourceRetained,
      );
      session.reported = SourceDeletionCapability.unverified;
      expect((await move()).outcome, UsbMoveOutcome.blocked);
      expect(session.deletes, 0);
    },
  );

  test('stale session, replacement, size change and permission loss block deletion', () async {
    for (final changed in <UsbMoveSource Function(int)>[
      (_) => session.source(sessionId: 'reconnected'),
      (_) => session.source(objectId: 'replacement'),
      (_) => session.source(size: 4),
      (_) => session.source(permission: SourceDeletionCapability.unverified),
    ]) {
      session.observation = changed;
      expect((await move()).outcome, UsbMoveOutcome.blocked);
    }
    expect(session.deletes, 0);
  });

  test(
    'changed source hash and failed Copy verification retain original',
    () async {
      session.observation = (_) => session.source(hash: '0' * 64);
      expect((await move()).outcome, UsbMoveOutcome.copiedSourceRetained);
      session.observation = null;
      copy.corruptSecondRead = true;
      copy.reads = 0;
      expect((await move()).outcome, UsbMoveOutcome.copyFailed);
      expect(session.deletes, 0);
    },
  );

  test('cancel and disconnect fail closed; later session recovers', () async {
    cancellation.cancel();
    expect((await move()).outcome, UsbMoveOutcome.cancelled);
    cancellation = UsbImportCancellation();
    session.connected = false;
    expect((await move()).outcome, UsbMoveOutcome.blocked);
    session.connected = true;
    expect((await move()).outcome, UsbMoveOutcome.moved);
    expect(session.deletes, 1);
  });

  test(
    'ambiguous deletion and unknown/present absence never claim Moved',
    () async {
      session.deletion = UsbDeleteResult.uncertain;
      expect((await move()).outcome, UsbMoveOutcome.deleteUnverified);
      session.deletion = UsbDeleteResult.deleted;
      session.state = UsbAbsenceState.unknown;
      expect((await move()).outcome, UsbMoveOutcome.deleteUnverified);
      session.state = UsbAbsenceState.present;
      expect((await move()).outcome, UsbMoveOutcome.deleteUnverified);
    },
  );
}
