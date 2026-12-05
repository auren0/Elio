import 'dart:typed_data';

import 'source_deletion_capability.dart';
import 'usb_importer.dart';
import 'usb_media_provider.dart';
import 'usb_move.dart';

/// Session contract for a future Android native transport. The current WPD
/// helper cannot provide atomic identity-conditional deletion, so production
/// code does not construct this adapter. Synthetic sessions exercise it.
abstract class AndroidMoveNativeSession {
  UsbMoveValidation? get validation;
  String get version;
  bool get connected;
  Future<SourceDeletionCapability> capability(UsbDevice device);
  Future<UsbMoveSource> inspect(UsbDevice device, UsbMedia item);
  Future<UsbDeleteResult> deleteOne(
    UsbMoveSource expected, {
    required UsbImportCancellation cancellation,
  });
  Future<UsbMoveAbsence> absence(UsbMoveSource expected);
}

class AndroidMoveAdapter implements UsbValidatedMoveTransport {
  AndroidMoveAdapter({
    required UsbMediaProvider copyProvider,
    required AndroidMoveNativeSession session,
  }) :
       // Keep public constructor names while retaining private transport fields.
       // ignore: prefer_initializing_formals
       _copyProvider = copyProvider,
       // ignore: prefer_initializing_formals
       _session = session;

  final UsbMediaProvider _copyProvider;
  final AndroidMoveNativeSession _session;

  @override
  UsbMoveValidation? get moveValidation =>
      _session.connected ? _session.validation : null;
  @override
  String get moveProviderVersion => _session.version;

  bool _matches(UsbMoveSource expected) {
    final validation = moveValidation;
    return validation != null &&
        validation.deviceId == expected.deviceId &&
        validation.stableDeviceId == expected.stableDeviceId &&
        validation.sessionId == expected.sessionId &&
        validation.providerVersion == _session.version;
  }

  @override
  Future<List<UsbDevice>> devices() => _copyProvider.devices();
  @override
  Stream<UsbMedia> media(UsbDevice device) => _copyProvider.media(device);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) =>
      _copyProvider.thumbnail(device, item);
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      _copyProvider.original(device, item);

  @override
  Future<SourceDeletionCapability> sourceDeletionCapability(
    UsbDevice device,
  ) async {
    if (!_session.connected || moveValidation?.deviceId != device.id) {
      return SourceDeletionCapability.unverified;
    }
    return _session.capability(device);
  }

  @override
  Future<UsbMoveSource> inspectSource(UsbDevice device, UsbMedia item) async {
    if (!_session.connected || moveValidation?.deviceId != device.id) {
      throw StateError('Android Move session is unavailable');
    }
    final source = await _session.inspect(device, item);
    // Let the coordinator classify a stale source as blocked before Copy.
    // Throwing here incorrectly surfaced a stale synthetic session as a Copy
    // failure, even though no Copy was attempted.
    return source;
  }

  @override
  Future<UsbDeleteResult> deleteExact(
    UsbMoveSource expected, {
    required UsbImportCancellation cancellation,
  }) async {
    cancellation.check();
    if (!_matches(expected)) return UsbDeleteResult.rejected;
    return _session.deleteOne(expected, cancellation: cancellation);
  }

  @override
  Future<UsbMoveAbsence> verifyAbsent(UsbMoveSource expected) async {
    if (!_matches(expected)) {
      return UsbMoveAbsence(expected, UsbAbsenceState.unknown);
    }
    return _session.absence(expected);
  }
}
