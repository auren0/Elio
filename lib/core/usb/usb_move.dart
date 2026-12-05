import 'dart:io';

import '../transfers/file_integrity.dart';
import 'source_deletion_capability.dart';
import 'usb_importer.dart';
import 'usb_media_provider.dart';

/// Evidence belongs to one tested device, adapter version and configuration.
/// A generic WPD capability flag can never create this validation.
class UsbMoveValidation {
  const UsbMoveValidation({
    required this.deviceId,
    required this.stableDeviceId,
    required this.providerVersion,
    required this.disposableTestEvidence,
    required this.sessionId,
  });
  final String deviceId,
      stableDeviceId,
      providerVersion,
      disposableTestEvidence,
      sessionId;
  bool get documented => [
    deviceId,
    stableDeviceId,
    providerVersion,
    disposableTestEvidence,
    sessionId,
  ].every((value) => value.trim().isNotEmpty);
}

enum UsbMoveObjectKind { photo, video, container, unknown }

class UsbMoveSource {
  const UsbMoveSource({
    required this.deviceId,
    required this.stableDeviceId,
    required this.sessionId,
    required this.objectId,
    required this.persistentId,
    required this.name,
    required this.size,
    required this.modified,
    required this.sha256,
    this.kind = UsbMoveObjectKind.unknown,
    this.deletionCapability = SourceDeletionCapability.unverified,
  });
  final String deviceId,
      stableDeviceId,
      sessionId,
      objectId,
      persistentId,
      name,
      sha256;
  final int size;
  final DateTime? modified;
  final UsbMoveObjectKind kind;
  final SourceDeletionCapability deletionCapability;

  bool sameAs(UsbMoveSource other) =>
      deviceId == other.deviceId &&
      stableDeviceId == other.stableDeviceId &&
      sessionId == other.sessionId &&
      objectId == other.objectId &&
      persistentId == other.persistentId &&
      name == other.name &&
      size == other.size &&
      modified == other.modified &&
      sha256 == other.sha256 &&
      kind == other.kind &&
      deletionCapability == other.deletionCapability;
}

enum UsbDeleteResult { deleted, rejected, uncertain }

enum UsbAbsenceState { absent, present, unknown }

/// A failed lookup or disconnected session must produce unknown, not absent.
class UsbMoveAbsence {
  const UsbMoveAbsence(this.source, this.state);
  final UsbMoveSource source;
  final UsbAbsenceState state;
  bool confirms(UsbMoveSource expected) =>
      state == UsbAbsenceState.absent && source.sameAs(expected);
}

/// Separate destructive boundary; currently implemented by test fixtures only.
/// An adapter must hold a single device session and atomically recheck identity,
/// per-object permission and cancellation before issuing ONE non-recursive
/// single-object deletion. No ID/path guessing, children or implicit retries.
/// Once issued, finish receipt/absence checks even if cancellation arrives.
abstract class UsbExactDeletionTransport {
  Future<SourceDeletionCapability> sourceDeletionCapability(UsbDevice device);
  Future<UsbMoveSource> inspectSource(UsbDevice device, UsbMedia item);
  Future<UsbDeleteResult> deleteExact(
    UsbMoveSource expected, {
    required UsbImportCancellation cancellation,
  });

  /// Confirm absence by persistent identity on the same live device/session;
  /// empty mappings alone, stale enumeration and transport errors are unknown.
  Future<UsbMoveAbsence> verifyAbsent(UsbMoveSource expected);
}

/// Reconnects invalidate validation. Version must identify the executing adapter
/// and configuration, rather than merely repeat a recorded evidence string.
/// No production USB provider implements this opt-in interface.
abstract class UsbValidatedMoveTransport
    implements UsbMediaProvider, UsbExactDeletionTransport {
  UsbMoveValidation? get moveValidation;
  String get moveProviderVersion;
}

enum UsbMoveOutcome {
  blocked,
  copyFailed,
  copiedSourceRetained,
  cancelled,
  deleteFailed,
  deleteUnverified,
  moved,
  skipped,
}

class UsbMoveResult {
  const UsbMoveResult(this.outcome, {this.copy, this.error});
  final UsbMoveOutcome outcome;
  final UsbCopyResult? copy;
  final Object? error;
}

/// Safety coordinator exercised with mocks only. It is intentionally not wired
/// to the UI or Windows WPD helper until disposable-media validation exists.
class UsbMoveCoordinator {
  UsbMoveCoordinator(this.provider);
  final UsbMediaProvider provider;
  // Different coordinators sharing a session must not race copying/removal.
  static final _busy = Expando<bool>();

  Future<UsbMoveResult> moveOne({
    required UsbDevice device,
    required UsbMedia item,
    required Directory destination,
    required UsbImportCancellation cancellation,
    required bool moveSelected,
    required Future<bool> Function(UsbCopyResult copy) confirmRemoval,
  }) async {
    if (_busy[provider] == true) {
      return const UsbMoveResult(UsbMoveOutcome.blocked);
    }
    _busy[provider] = true;
    UsbCopyResult? copy;
    var deletionStarted = false;
    try {
      cancellation.check();
      final transport = provider;
      if (!moveSelected || transport is! UsbValidatedMoveTransport) {
        return const UsbMoveResult(UsbMoveOutcome.blocked);
      }
      final validation = transport.moveValidation;
      if (validation == null ||
          !validation.documented ||
          validation.deviceId != device.id ||
          validation.providerVersion != transport.moveProviderVersion ||
          item.persistentId == null ||
          item.persistentId!.isEmpty ||
          await transport.sourceDeletionCapability(device) !=
              SourceDeletionCapability.reportedAvailable) {
        return const UsbMoveResult(UsbMoveOutcome.blocked);
      }
      cancellation.check();
      final source = await transport.inspectSource(device, item);
      if (source.deviceId != device.id ||
          source.stableDeviceId != validation.stableDeviceId ||
          source.sessionId != validation.sessionId ||
          source.objectId.isEmpty ||
          source.objectId != item.id ||
          source.persistentId != item.persistentId ||
          source.name != item.name ||
          source.size != item.size ||
          source.modified != item.modified ||
          source.size < 0 ||
          source.kind !=
              (item.video
                  ? UsbMoveObjectKind.video
                  : UsbMoveObjectKind.photo) ||
          source.deletionCapability !=
              SourceDeletionCapability.reportedAvailable ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(source.sha256)) {
        return const UsbMoveResult(UsbMoveOutcome.blocked);
      }
      copy = await UsbImporter(provider).copyOne(
        device: device,
        item: item,
        destination: destination,
        cancellation: cancellation,
      );
      cancellation.check();
      if (!copy.sourceVerified || copy.sha256 != source.sha256) {
        return UsbMoveResult(UsbMoveOutcome.copiedSourceRetained, copy: copy);
      }
      // This is an explicit removal confirmation, after verified copying.
      if (!await confirmRemoval(copy)) {
        return UsbMoveResult(UsbMoveOutcome.copiedSourceRetained, copy: copy);
      }
      cancellation.check();
      final savedHash = await sha256File(
        copy.file,
        checkCancelled: cancellation.check,
      );
      final current = await transport.inspectSource(device, item);
      cancellation.check();
      if (savedHash != copy.sha256 ||
          !source.sameAs(current) ||
          !identical(validation, transport.moveValidation) ||
          validation.providerVersion != transport.moveProviderVersion) {
        return UsbMoveResult(UsbMoveOutcome.copiedSourceRetained, copy: copy);
      }
      // Exactly one attempt. A timeout/exception is ambiguous, never retryable.
      deletionStarted = true;
      final result = await transport.deleteExact(
        current,
        cancellation: cancellation,
      );
      if (result == UsbDeleteResult.rejected) {
        return UsbMoveResult(UsbMoveOutcome.deleteFailed, copy: copy);
      }
      if (result == UsbDeleteResult.uncertain ||
          !(await transport.verifyAbsent(current)).confirms(current) ||
          !identical(validation, transport.moveValidation) ||
          validation.providerVersion != transport.moveProviderVersion) {
        return UsbMoveResult(UsbMoveOutcome.deleteUnverified, copy: copy);
      }
      return UsbMoveResult(UsbMoveOutcome.moved, copy: copy);
    } on UsbImportCancelled catch (error) {
      return UsbMoveResult(
        deletionStarted
            ? UsbMoveOutcome.deleteUnverified
            : UsbMoveOutcome.cancelled,
        copy: copy,
        error: error,
      );
    } catch (error) {
      return UsbMoveResult(
        deletionStarted
            ? UsbMoveOutcome.deleteUnverified
            : copy == null
            ? UsbMoveOutcome.copyFailed
            : UsbMoveOutcome.copiedSourceRetained,
        copy: copy,
        error: error,
      );
    } finally {
      _busy[provider] = false;
    }
  }

  Future<List<UsbMoveResult>> moveBatch({
    required UsbDevice device,
    required List<UsbMedia> items,
    required Directory destination,
    required UsbImportCancellation cancellation,
    required bool moveSelected,
    required Future<bool> Function(UsbMedia item, UsbCopyResult copy)
    confirmRemoval,
  }) async {
    final results = <UsbMoveResult>[];
    final seen = <String>{};
    for (final item in items) {
      if (cancellation.cancelled) break;
      if (!seen.add(
        item.persistentId?.isNotEmpty == true ? item.persistentId! : item.id,
      )) {
        results.add(const UsbMoveResult(UsbMoveOutcome.skipped));
        continue;
      }
      final result = await moveOne(
        device: device,
        item: item,
        destination: destination,
        cancellation: cancellation,
        moveSelected: moveSelected,
        confirmRemoval: (copy) => confirmRemoval(item, copy),
      );
      results.add(result);
      // An uncertain transport state invalidates the rest of a destructive batch.
      if (result.outcome == UsbMoveOutcome.deleteUnverified) break;
    }
    return results;
  }
}
