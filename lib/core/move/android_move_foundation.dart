import 'dart:async';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'move_receipt.dart';
import 'move_receipt_store.dart';
import 'move_state.dart';

/// Largest batch one MediaStore trash request accepts. Must not exceed
/// `MAX_BATCH_SIZE` in MediaStoreTrashBridge.kt.
const androidMoveMaxItems = 50;

/// Deletion strategy used with Android MediaStore.
enum AndroidMediaStoreStrategy {
  /// Uses MediaStore.createTrashRequest (Android 11+ / API 30+).
  /// Safe: media is moved to system Trash for 30 days and can be recovered.
  trash,

  /// Uses MediaStore.createDeleteRequest (Android 11+ / API 30+).
  /// Irreversible: media is permanently removed immediately upon user consent.
  permanentDelete,
}

/// Operational capability reported by the Android device for Move.
class AndroidMoveCapability {
  const AndroidMoveCapability({
    required this.supported,
    required this.strategy,
    required this.androidApiLevel,
    required this.requiresSystemDialog,
    required this.isDryRunOnly,
    this.reason,
  });

  final bool supported;
  final AndroidMediaStoreStrategy strategy;
  final int androidApiLevel;
  final bool requiresSystemDialog;
  final bool isDryRunOnly;
  final String? reason;
}

/// Outcome of a single-item Android Move deletion execution attempt.
enum AndroidMoveOutcome {
  /// Media was moved to Trash / deleted and absence was confirmed.
  success,

  /// User declined or dismissed the Android system confirmation dialog.
  userDenied,

  /// Source item was modified on device between Copy and deletion request.
  sourceModified,

  /// Source item was already missing or inaccessible.
  sourceMissing,

  /// Network disconnected or request timed out before confirmation returned.
  uncertain,

  /// Android MediaStore returned an explicit unrecoverable error.
  error,
}

/// Granular status outcome of an individual item within a batch Move request.
enum AndroidMoveItemOutcome {
  /// Item confirmed trashed in MediaStore (IS_TRASHED == 1).
  trashed,

  /// Item remains active in MediaStore library (IS_TRASHED == 0).
  active,

  /// Item was not found in MediaStore.
  missing,

  /// User denied system dialog.
  userDenied,

  /// Item was altered on device prior to trash dispatch.
  sourceModified,

  /// Outcome could not be decisively verified.
  uncertain,

  /// An error occurred querying or processing the item.
  error,
}

/// Detailed result for an individual item in a batch operation.
class AndroidMoveItemResult {
  const AndroidMoveItemResult({
    required this.moveOpId,
    required this.uri,
    required this.outcome,
    required this.isTrashed,
    this.errorMessage,
  });

  final String moveOpId;
  final String uri;
  final AndroidMoveItemOutcome outcome;
  final bool isTrashed;
  final String? errorMessage;
}

/// High-level status of a batch Move operation.
enum AndroidMoveBatchStatus {
  completed,
  userDenied,
  aborted,
  failed,
}

/// Structured outcome of a batch Move deletion request.
class AndroidMoveBatchExecutionResult {
  const AndroidMoveBatchExecutionResult({
    required this.status,
    required this.items,
    this.resultCode,
    this.errorMessage,
  });

  final AndroidMoveBatchStatus status;
  final List<AndroidMoveItemResult> items;
  final int? resultCode;
  final String? errorMessage;

  /// True if all items were successfully trashed.
  bool get allTrashed =>
      items.isNotEmpty &&
      items.every((i) => i.isTrashed && i.outcome == AndroidMoveItemOutcome.trashed);

  int get trashedCount => items.where((i) => i.isTrashed).length;
  int get deniedCount => items.where((i) => i.outcome == AndroidMoveItemOutcome.userDenied).length;
  int get failedCount => items.where((i) => !i.isTrashed && i.outcome != AndroidMoveItemOutcome.userDenied).length;
}

/// Status of an individual media item when queried directly from MediaStore.
class AndroidMoveItemStatus {
  const AndroidMoveItemStatus({
    required this.outcome,
    required this.isTrashed,
    this.errorMessage,
  });

  final AndroidMoveItemOutcome outcome;
  final bool isTrashed;
  final String? errorMessage;
}

class AndroidMoveExecutionResult {
  const AndroidMoveExecutionResult({
    required this.outcome,
    this.errorMessage,
    this.intentSenderRequired = false,
  });

  final AndroidMoveOutcome outcome;
  final String? errorMessage;
  final bool intentSenderRequired;
}

/// Backend interface for Android MediaStore deletion requests.
abstract class AndroidMoveBackend {
  Future<AndroidMoveCapability> checkCapability();

  Future<AndroidMoveExecutionResult> requestDeletion({
    required SentMoveItem item,
    required bool isDryRun,
  });

  Future<AndroidMoveBatchExecutionResult> requestBatchDeletion({
    required List<SentMoveItem> items,
    required bool isDryRun,
  });

  Future<bool> verifyAbsence(String contentUri);

  Future<AndroidMoveItemStatus> queryItemStatus(String contentUri, int mediaId);
}

/// Production native Android MediaStore backend communicating via platform channel.
/// Uses MediaStore.createTrashRequest (API 30+) and enforces the developer test gate.
class AndroidMediaStoreNativeBackend implements AndroidMoveBackend {
  AndroidMediaStoreNativeBackend({
    MethodChannel? channelOverride,
  }) : _channel = channelOverride ?? const MethodChannel('elio/android_mediastore_move');

  final MethodChannel _channel;

  @override
  Future<AndroidMoveCapability> checkCapability() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('checkCapability');
      if (res == null) {
        return const AndroidMoveCapability(
          supported: false,
          strategy: AndroidMediaStoreStrategy.trash,
          androidApiLevel: 0,
          requiresSystemDialog: true,
          isDryRunOnly: false,
          reason: 'Native bridge returned null response',
        );
      }

      return AndroidMoveCapability(
        supported: res['supported'] as bool? ?? false,
        strategy: AndroidMediaStoreStrategy.trash,
        androidApiLevel: res['androidApiLevel'] as int? ?? 0,
        requiresSystemDialog: res['requiresSystemDialog'] as bool? ?? true,
        isDryRunOnly: res['isDryRunOnly'] as bool? ?? false,
        reason: res['reason'] as String?,
      );
    } on PlatformException catch (e) {
      return AndroidMoveCapability(
        supported: false,
        strategy: AndroidMediaStoreStrategy.trash,
        androidApiLevel: 0,
        requiresSystemDialog: true,
        isDryRunOnly: false,
        reason: 'Capability check error: ${e.message}',
      );
    }
  }

  @override
  Future<AndroidMoveBatchExecutionResult> requestBatchDeletion({
    required List<SentMoveItem> items,
    required bool isDryRun,
  }) async {
    if (items.isEmpty) {
      return const AndroidMoveBatchExecutionResult(
        status: AndroidMoveBatchStatus.completed,
        items: [],
      );
    }

    final rawItems = items
        .map(
          (sent) => {
            'moveOpId': sent.moveOpId,
            'uri': sent.sourceUri,
            'mediaId': sent.mediaId,
            'name': sent.name,
            'size': sent.size,
            'generation': sent.generation,
          },
        )
        .toList();

    try {
      debugPrint('[ELIO_MOVE] NativeBackend: Invoking MethodChannel elio/android_mediastore_move requestTrashBatch for ${rawItems.length} item(s)');
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'requestTrashBatch',
        {'items': rawItems},
      );
      debugPrint('[ELIO_MOVE] NativeBackend: MethodChannel returned status=${res?['status']}, resultCode=${res?['resultCode']}');

      if (res == null) {
        return const AndroidMoveBatchExecutionResult(
          status: AndroidMoveBatchStatus.failed,
          items: [],
          errorMessage: 'Native trash request returned null',
        );
      }

      final statusStr = res['status'] as String? ?? 'failed';
      final status = switch (statusStr) {
        'completed' => AndroidMoveBatchStatus.completed,
        'user_denied' => AndroidMoveBatchStatus.userDenied,
        'aborted' => AndroidMoveBatchStatus.aborted,
        _ => AndroidMoveBatchStatus.failed,
      };

      final rawOutcomes = (res['items'] as List?)?.whereType<Map>() ?? [];
      final parsedItems = <AndroidMoveItemResult>[];

      for (final raw in rawOutcomes) {
        final outcomeStr = raw['outcome'] as String? ?? 'uncertain';
        final outcome = switch (outcomeStr) {
          'trashed' => AndroidMoveItemOutcome.trashed,
          'active' => AndroidMoveItemOutcome.active,
          'missing' => AndroidMoveItemOutcome.missing,
          'user_denied' => AndroidMoveItemOutcome.userDenied,
          'source_modified' => AndroidMoveItemOutcome.sourceModified,
          _ => AndroidMoveItemOutcome.uncertain,
        };

        parsedItems.add(
          AndroidMoveItemResult(
            moveOpId: raw['moveOpId'] as String? ?? '',
            uri: raw['uri'] as String? ?? '',
            outcome: outcome,
            isTrashed: raw['isTrashed'] as bool? ?? false,
          ),
        );
      }

      return AndroidMoveBatchExecutionResult(
        status: status,
        items: parsedItems,
        resultCode: res['resultCode'] as int?,
        errorMessage: res['error'] as String?,
      );
    } on PlatformException catch (e) {
      return AndroidMoveBatchExecutionResult(
        status: AndroidMoveBatchStatus.failed,
        items: [],
        errorMessage: '${e.code}: ${e.message}',
      );
    }
  }

  @override
  Future<AndroidMoveExecutionResult> requestDeletion({
    required SentMoveItem item,
    required bool isDryRun,
  }) async {
    final batchResult = await requestBatchDeletion(items: [item], isDryRun: isDryRun);

    return switch (batchResult.status) {
      AndroidMoveBatchStatus.completed => () {
        final item = batchResult.items.firstOrNull;
        if (item != null && item.isTrashed) {
          return const AndroidMoveExecutionResult(outcome: AndroidMoveOutcome.success);
        } else {
          return const AndroidMoveExecutionResult(outcome: AndroidMoveOutcome.uncertain);
        }
      }(),
      AndroidMoveBatchStatus.userDenied => const AndroidMoveExecutionResult(
        outcome: AndroidMoveOutcome.userDenied,
      ),
      AndroidMoveBatchStatus.aborted => AndroidMoveExecutionResult(
        outcome: AndroidMoveOutcome.sourceModified,
        errorMessage: batchResult.errorMessage,
      ),
      AndroidMoveBatchStatus.failed => AndroidMoveExecutionResult(
        outcome: AndroidMoveOutcome.error,
        errorMessage: batchResult.errorMessage,
      ),
    };
  }

  @override
  Future<AndroidMoveItemStatus> queryItemStatus(String contentUri, int mediaId) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'queryItemStatus',
        {'uri': contentUri, 'mediaId': mediaId},
      );

      if (res == null) {
        return const AndroidMoveItemStatus(
          outcome: AndroidMoveItemOutcome.uncertain,
          isTrashed: false,
          errorMessage: 'Null response from native query',
        );
      }

      final outcomeStr = res['outcome'] as String? ?? 'uncertain';
      final outcome = switch (outcomeStr) {
        'trashed' => AndroidMoveItemOutcome.trashed,
        'active' => AndroidMoveItemOutcome.active,
        'missing' => AndroidMoveItemOutcome.missing,
        _ => AndroidMoveItemOutcome.uncertain,
      };

      return AndroidMoveItemStatus(
        outcome: outcome,
        isTrashed: res['isTrashed'] as bool? ?? false,
        errorMessage: res['error'] as String?,
      );
    } on PlatformException catch (e) {
      return AndroidMoveItemStatus(
        outcome: AndroidMoveItemOutcome.uncertain,
        isTrashed: false,
        errorMessage: '${e.code}: ${e.message}',
      );
    }
  }

  @override
  Future<bool> verifyAbsence(String contentUri) async {
    final status = await queryItemStatus(contentUri, 0);
    return status.isTrashed || status.outcome == AndroidMoveItemOutcome.trashed;
  }
}

/// Testable dry-run backend that exercises the entire Move state machine
/// without invoking destructive Android MediaStore APIs.
/// Strictly refuses execution when [isDryRun] is false.
class AndroidMoveDryRunBackend implements AndroidMoveBackend {
  AndroidMoveDryRunBackend({
    this.simulatedOutcome = AndroidMoveOutcome.success,
    this.simulatedError,
    this.currentSourceGeneration,
    this.sourceExists = true,
  });

  AndroidMoveOutcome simulatedOutcome;
  String? simulatedError;
  int? currentSourceGeneration;
  bool sourceExists;

  final List<String> dryRunLog = [];

  @override
  Future<AndroidMoveCapability> checkCapability() async {
    return const AndroidMoveCapability(
      supported: true,
      strategy: AndroidMediaStoreStrategy.trash,
      androidApiLevel: 34,
      requiresSystemDialog: true,
      isDryRunOnly: true,
      reason: 'Phase 2 dry-run foundation active; destructive APIs disabled',
    );
  }

  @override
  Future<AndroidMoveBatchExecutionResult> requestBatchDeletion({
    required List<SentMoveItem> items,
    required bool isDryRun,
  }) async {
    if (!isDryRun) {
      throw StateError(
        'Security violation: AndroidMoveDryRunBackend cannot execute real deletion. isDryRun must be true.',
      );
    }

    final results = <AndroidMoveItemResult>[];
    for (final r in items) {
      dryRunLog.add(
        '[DRY RUN] requestBatchDeletion for: ${r.sourceUri} (moveOpId: ${r.moveOpId})',
      );

      final currentGen = currentSourceGeneration ?? r.generation;
      if (currentGen != r.generation) {
        return AndroidMoveBatchExecutionResult(
          status: AndroidMoveBatchStatus.aborted,
          errorMessage: 'Source generation altered on device for ${r.name}',
          items: [
            AndroidMoveItemResult(
              moveOpId: r.moveOpId,
              uri: r.sourceUri,
              outcome: AndroidMoveItemOutcome.sourceModified,
              isTrashed: false,
            ),
          ],
        );
      }

      if (!sourceExists) {
        return AndroidMoveBatchExecutionResult(
          status: AndroidMoveBatchStatus.aborted,
          errorMessage: 'Source item not found on device: ${r.name}',
          items: [
            AndroidMoveItemResult(
              moveOpId: r.moveOpId,
              uri: r.sourceUri,
              outcome: AndroidMoveItemOutcome.missing,
              isTrashed: false,
            ),
          ],
        );
      }

      final itemOutcome = switch (simulatedOutcome) {
        AndroidMoveOutcome.success => AndroidMoveItemOutcome.trashed,
        AndroidMoveOutcome.userDenied => AndroidMoveItemOutcome.userDenied,
        AndroidMoveOutcome.sourceModified => AndroidMoveItemOutcome.sourceModified,
        AndroidMoveOutcome.sourceMissing => AndroidMoveItemOutcome.missing,
        AndroidMoveOutcome.uncertain => AndroidMoveItemOutcome.uncertain,
        AndroidMoveOutcome.error => AndroidMoveItemOutcome.error,
      };

      results.add(
        AndroidMoveItemResult(
          moveOpId: r.moveOpId,
          uri: r.sourceUri,
          outcome: itemOutcome,
          isTrashed: simulatedOutcome == AndroidMoveOutcome.success,
          errorMessage: simulatedError,
        ),
      );
    }

    final batchStatus = switch (simulatedOutcome) {
      AndroidMoveOutcome.success => AndroidMoveBatchStatus.completed,
      AndroidMoveOutcome.userDenied => AndroidMoveBatchStatus.userDenied,
      AndroidMoveOutcome.sourceModified => AndroidMoveBatchStatus.aborted,
      AndroidMoveOutcome.sourceMissing => AndroidMoveBatchStatus.aborted,
      AndroidMoveOutcome.uncertain => AndroidMoveBatchStatus.completed,
      AndroidMoveOutcome.error => AndroidMoveBatchStatus.failed,
    };

    return AndroidMoveBatchExecutionResult(
      status: batchStatus,
      items: results,
      errorMessage: simulatedError,
    );
  }

  @override
  Future<AndroidMoveExecutionResult> requestDeletion({
    required SentMoveItem item,
    required bool isDryRun,
  }) async {
    final batchRes = await requestBatchDeletion(items: [item], isDryRun: isDryRun);

    return switch (batchRes.status) {
      AndroidMoveBatchStatus.completed => () {
        final item = batchRes.items.firstOrNull;
        if (item != null && item.isTrashed) {
          return const AndroidMoveExecutionResult(outcome: AndroidMoveOutcome.success);
        } else if (item?.outcome == AndroidMoveItemOutcome.uncertain) {
          return const AndroidMoveExecutionResult(outcome: AndroidMoveOutcome.uncertain);
        } else {
          return const AndroidMoveExecutionResult(outcome: AndroidMoveOutcome.error);
        }
      }(),
      AndroidMoveBatchStatus.userDenied => const AndroidMoveExecutionResult(
        outcome: AndroidMoveOutcome.userDenied,
      ),
      AndroidMoveBatchStatus.aborted => AndroidMoveExecutionResult(
        outcome: AndroidMoveOutcome.sourceModified,
        errorMessage: batchRes.errorMessage,
      ),
      AndroidMoveBatchStatus.failed => AndroidMoveExecutionResult(
        outcome: AndroidMoveOutcome.error,
        errorMessage: batchRes.errorMessage,
      ),
    };
  }

  @override
  Future<AndroidMoveItemStatus> queryItemStatus(String contentUri, int mediaId) async {
    return AndroidMoveItemStatus(
      outcome: simulatedOutcome == AndroidMoveOutcome.success
          ? AndroidMoveItemOutcome.trashed
          : AndroidMoveItemOutcome.active,
      isTrashed: simulatedOutcome == AndroidMoveOutcome.success,
    );
  }

  @override
  Future<bool> verifyAbsence(String contentUri) async {
    return simulatedOutcome == AndroidMoveOutcome.success;
  }
}

/// Coordinates the end-to-end execution of safe Move operations for Android media items.
/// What the receiving PC answered when asked, right before the Trash dialog,
/// to re-hash its copies. While [release] has not been called the PC keeps
/// every confirmed copy open so that nothing can change or delete it.
class MoveReceiverCheck {
  MoveReceiverCheck({required this.statuses, required this.release});

  /// receiptId -> `ok`, `missing`, `changed`, `unavailable` or `unknown`.
  final Map<String, String> statuses;
  final Future<void> Function() release;
}

/// Why the PC check stopped a Move. [name] is the phone file name.
class MoveReceiverCheckFailure {
  const MoveReceiverCheckFailure(this.status, this.name);

  /// One of the [MoveReceiverCheck.statuses] values, or `unreachable`.
  final String status;
  final String name;
}

/// What startup reconciliation found for an interrupted Move. Nothing is
/// deleted or re-requested; MediaStore is only asked where each original is.
class MoveReconcileSummary {
  const MoveReconcileSummary({
    this.trashed = const [],
    this.retained = const [],
    this.uncertain = const [],
  });
  final List<String> trashed, retained, uncertain;
  bool get isEmpty => trashed.isEmpty && retained.isEmpty && uncertain.isEmpty;
}

class AndroidMoveCoordinator {
  AndroidMoveCoordinator({
    required this.backend,
    required this.receiptStore,
    this.verifyLocalDestination = false,
  });

  final AndroidMoveBackend backend;
  final MoveReceiptStore receiptStore;
  final bool verifyLocalDestination;

  /// Most recent error reason explaining why Move was blocked or failed.
  String? lastErrorReason;

  /// Per-item error descriptions.
  final Map<String, String> lastItemErrors = {};

  /// Set when a receipt failed verification; nothing was dispatched then.
  MoveReceiptRejection? lastRejection;
  String? rejectedName;

  /// Set when the PC re-check refused the batch; nothing was dispatched then.
  MoveReceiverCheckFailure? lastReceiverCheckFailure;

  /// Executes Move for a single verified receipt.
  Future<MoveState> executeMove({
    required VerifiedCopyReceipt receipt,
    required SentMoveItem sent,
    required String actualPeerFingerprint,
    String? actualReceiverFingerprint,
    String? trustedReceiverCertificatePem,
    RSAPublicKey? trustedReceiverPublicKey,
    required Future<bool> Function(VerifiedCopyReceipt receipt) confirmMoveWithUser,
    bool isDryRun = true,
  }) async {
    final batchResults = await executeBatchMove(
      receipts: [receipt],
      sentItems: [sent],
      actualPeerFingerprint: actualPeerFingerprint,
      actualReceiverFingerprint: actualReceiverFingerprint,
      trustedReceiverCertificatePem: trustedReceiverCertificatePem,
      trustedReceiverPublicKey: trustedReceiverPublicKey,
      confirmBatchMoveWithUser: (list) => confirmMoveWithUser(list.first),
      isDryRun: isDryRun,
    );

    return batchResults[receipt.receiptId] ?? MoveState.failed;
  }

  /// Executes batch Move for multiple verified receipts in a single user confirmation.
  /// `sentItems[i]` is what the phone sent for `receipts[i]`. One rejected
  /// receipt keeps every original of the batch.
  Future<Map<String, MoveState>> executeBatchMove({
    required List<VerifiedCopyReceipt> receipts,
    required List<SentMoveItem> sentItems,
    required String actualPeerFingerprint,
    String? actualReceiverFingerprint,
    String? trustedReceiverCertificatePem,
    RSAPublicKey? trustedReceiverPublicKey,
    required Future<bool> Function(List<VerifiedCopyReceipt> receipts) confirmBatchMoveWithUser,
    Future<MoveReceiverCheck> Function(List<VerifiedCopyReceipt> receipts)?
    checkOnReceiver,
    bool isDryRun = true,
  }) async {
    final results = <String, MoveState>{};
    lastErrorReason = null;
    lastItemErrors.clear();
    lastRejection = null;
    rejectedName = null;
    lastReceiverCheckFailure = null;

    if (receipts.isEmpty) return results;

    debugPrint('[ELIO_MOVE] Coordinator: executeBatchMove started with ${receipts.length} receipt(s) (dryRun: $isDryRun)');

    // A real Move with copies on another machine must have that machine
    // re-check and hold them right before the Trash dialog.
    if (!isDryRun && !verifyLocalDestination && checkOnReceiver == null) {
      throw StateError('Move requires the receiving PC to re-check its copies');
    }

    final distinct =
        receipts.map((r) => r.receiptId).toSet().length == receipts.length &&
        sentItems.map((s) => s.moveOpId).toSet().length == sentItems.length;
    if (receipts.length != sentItems.length || !distinct) {
      lastRejection = MoveReceiptRejection.mismatch;
      rejectedName = sentItems.firstOrNull?.name;
      lastErrorReason = 'Receipts do not correspond one-to-one to the sent files';
      return {for (final r in receipts) r.receiptId: MoveState.sourceRetained};
    }

    final validReceipts = <VerifiedCopyReceipt>[];
    final expected = <String, SentMoveItem>{};

    // Step 1: Pre-authorization validation for all receipts
    for (var i = 0; i < receipts.length; i++) {
      final receipt = receipts[i];
      final sent = sentItems[i];
      expected[receipt.receiptId] = sent;
      await receiptStore.recordReceipt(receipt);
      debugPrint('[ELIO_MOVE] Coordinator: Validating receipt ${receipt.receiptId} (moveOpId: ${receipt.moveOpId})');

      try {
        await receipt.validateForDeletion(
          actualPeerFingerprint: actualPeerFingerprint,
          actualReceiverFingerprint: actualReceiverFingerprint,
          trustedReceiverCertificatePem: trustedReceiverCertificatePem,
          trustedReceiverPublicKey: trustedReceiverPublicKey,
          actualSourceUri: sent.sourceUri,
          currentSourceGeneration: sent.generation,
          expectedSourceSize: sent.size,
          expectedSha256: sent.sha256,
          expectedMoveOpId: sent.moveOpId,
          expectedMediaId: sent.mediaId,
          requireSignature: true,
          verifyLocalDestination: verifyLocalDestination,
        );
        debugPrint('[ELIO_MOVE] Coordinator: Receipt ${receipt.receiptId} passed cryptographic and identity validation');
      } catch (e) {
        final errText = 'Pre-authorization validation failed: $e';
        lastRejection ??= e is MoveReceiptRejected ? e.kind : MoveReceiptRejection.invalid;
        rejectedName ??= sent.name;
        debugPrint('[ELIO_MOVE] Coordinator: Receipt ${receipt.receiptId} rejected: $errText');
        lastErrorReason = errText;
        lastItemErrors[receipt.receiptId] = errText;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.sourceRetained,
          reason: errText,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.sourceRetained;
        continue;
      }

      // Re-verify destination file integrity on disk only if destination is local
      if (verifyLocalDestination) {
        final destOk = await receiptStore.reverifyDestination(receipt);
        if (!destOk) {
          const errText = 'Destination file altered or missing on disk prior to confirmation';
          lastRejection ??= MoveReceiptRejection.invalid;
          rejectedName ??= sent.name;
          debugPrint('[ELIO_MOVE] Coordinator: Receipt ${receipt.receiptId} rejected: $errText');
          lastErrorReason = errText;
          lastItemErrors[receipt.receiptId] = errText;
          await receiptStore.updateState(
            receipt.receiptId,
            MoveState.sourceRetained,
            reason: errText,
            isDryRun: isDryRun,
          );
          results[receipt.receiptId] = MoveState.sourceRetained;
          continue;
        }
      }

      validReceipts.add(receipt);
    }

    if (lastRejection != null) {
      for (final receipt in validReceipts) {
        const reason = 'Original retained: another receipt in this batch was rejected';
        lastItemErrors[receipt.receiptId] = reason;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.sourceRetained,
          reason: reason,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.sourceRetained;
      }
      return results;
    }

    if (validReceipts.isEmpty) {
      debugPrint('[ELIO_MOVE] Coordinator: No valid receipts remain for Move authorization');
      return results;
    }

    // Step 2: Solicit explicit user Move confirmation for the verified batch
    debugPrint('[ELIO_MOVE] Coordinator: Requesting user batch confirmation for ${validReceipts.length} item(s)');
    final confirmed = await confirmBatchMoveWithUser(validReceipts);
    if (!confirmed) {
      debugPrint('[ELIO_MOVE] Coordinator: User cancelled Move batch confirmation');
      lastErrorReason = 'User cancelled Move authorization';
      for (final receipt in validReceipts) {
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.sourceRetained,
          reason: 'User declined Move authorization prompt',
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.sourceRetained;
        lastItemErrors[receipt.receiptId] = 'User declined Move prompt';
      }
      return results;
    }

    // Step 2b: The PC re-hashes every copy and keeps them locked until the
    // Trash dialog is over. Any doubt keeps every original of the batch.
    MoveReceiverCheck? hold;
    if (checkOnReceiver != null) {
      String failure = 'unreachable';
      VerifiedCopyReceipt? failed = validReceipts.first;
      try {
        hold = await checkOnReceiver(validReceipts);
        failed = null;
        for (final receipt in validReceipts) {
          final status = hold.statuses[receipt.receiptId] ?? 'unknown';
          if (status != 'ok') {
            failure = status;
            failed = receipt;
            break;
          }
        }
      } catch (e) {
        debugPrint('[ELIO_MOVE] Coordinator: PC re-check failed: $e');
      }
      if (failed != null) {
        await _release(hold);
        final name = expected[failed.receiptId]!.name;
        lastReceiverCheckFailure = MoveReceiverCheckFailure(failure, name);
        lastErrorReason = 'PC re-check refused "$name": $failure';
        debugPrint('[ELIO_MOVE] Coordinator: $lastErrorReason');
        for (final receipt in validReceipts) {
          lastItemErrors[receipt.receiptId] = lastErrorReason!;
          await receiptStore.updateState(
            receipt.receiptId,
            MoveState.sourceRetained,
            reason: lastErrorReason,
            isDryRun: isDryRun,
          );
          results[receipt.receiptId] = MoveState.sourceRetained;
        }
        return results;
      }
    }
    try {
      return await _authorizeAndDispatch(
        validReceipts: validReceipts,
        expected: expected,
        results: results,
        isDryRun: isDryRun,
      );
    } finally {
      await _release(hold);
    }
  }

  static Future<void> _release(MoveReceiverCheck? hold) async {
    try {
      await hold?.release();
    } catch (e) {
      debugPrint('[ELIO_MOVE] Coordinator: releasing the PC hold failed: $e');
    }
  }

  Future<Map<String, MoveState>> _authorizeAndDispatch({
    required List<VerifiedCopyReceipt> validReceipts,
    required Map<String, SentMoveItem> expected,
    required Map<String, MoveState> results,
    required bool isDryRun,
  }) async {
    // Step 3: Authorize deletion and transition to deletionRequested
    final authorizedReceipts = <VerifiedCopyReceipt>[];
    for (final receipt in validReceipts) {
      try {
        await receiptStore.authorizeDeletion(
          receipt.receiptId,
          reverifyLocalFile: verifyLocalDestination,
        );
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.deletionRequested,
          reason: 'Deletion request dispatched to Android backend (dry-run: $isDryRun)',
          isDryRun: isDryRun,
        );
        authorizedReceipts.add(receipt);
        debugPrint('[ELIO_MOVE] Coordinator: Deletion authorized for receipt ${receipt.receiptId}');
      } catch (e) {
        final errText = 'Authorization failed: $e';
        debugPrint('[ELIO_MOVE] Coordinator: Authorization error for ${receipt.receiptId}: $errText');
        lastErrorReason = errText;
        lastItemErrors[receipt.receiptId] = errText;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.sourceRetained,
          reason: errText,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.sourceRetained;
      }
    }

    if (authorizedReceipts.isEmpty) {
      debugPrint('[ELIO_MOVE] Coordinator: No receipts authorized for dispatch');
      return results;
    }

    // Step 4: Dispatch batch trash request to Android backend
    debugPrint('[ELIO_MOVE] Coordinator: Dispatching ${authorizedReceipts.length} item(s) to backend');
    final batchResult = await backend.requestBatchDeletion(
      items: [for (final r in authorizedReceipts) expected[r.receiptId]!],
      isDryRun: isDryRun,
    );
    debugPrint('[ELIO_MOVE] Coordinator: Backend returned status=${batchResult.status}, items=${batchResult.items.length}');

    // Step 5: Process per-item results
    final itemResultsMap = {for (final item in batchResult.items) item.moveOpId: item};

    for (final receipt in authorizedReceipts) {
      final item = itemResultsMap[receipt.moveOpId];

      if (batchResult.status == AndroidMoveBatchStatus.userDenied ||
          item?.outcome == AndroidMoveItemOutcome.userDenied) {
        const reason = 'User denied system permission prompt on Android device';
        debugPrint('[ELIO_MOVE] Coordinator: Item ${receipt.moveOpId} user denied');
        lastErrorReason = reason;
        lastItemErrors[receipt.receiptId] = reason;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.sourceRetained,
          reason: reason,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.sourceRetained;
      } else if (item != null && item.isTrashed) {
        final targetState = isDryRun ? MoveState.dryRunSuccess : MoveState.moved;
        final targetReason = isDryRun
            ? 'Dry-run deletion simulated successfully (source preserved)'
            : 'Deletion confirmed and source absence verified';
        debugPrint('[ELIO_MOVE] Coordinator: Item ${receipt.moveOpId} successfully trashed -> $targetState');
        await receiptStore.updateState(
          receipt.receiptId,
          targetState,
          reason: targetReason,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = targetState;
      } else if (item?.outcome == AndroidMoveItemOutcome.sourceModified ||
          batchResult.status == AndroidMoveBatchStatus.aborted) {
        final reason = 'Source item generation altered on device prior to trash dispatch: ${batchResult.errorMessage}';
        debugPrint('[ELIO_MOVE] Coordinator: Item ${receipt.moveOpId} source modified -> retained');
        lastErrorReason = reason;
        lastItemErrors[receipt.receiptId] = reason;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.sourceRetained,
          reason: reason,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.sourceRetained;
      } else if (batchResult.status == AndroidMoveBatchStatus.failed) {
        final reason = 'Android backend returned error: ${batchResult.errorMessage}';
        debugPrint('[ELIO_MOVE] Coordinator: Item ${receipt.moveOpId} failed -> $reason');
        lastErrorReason = reason;
        lastItemErrors[receipt.receiptId] = reason;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.failed,
          reason: reason,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.failed;
      } else {
        const reason = 'Trash status could not be decisively verified';
        debugPrint('[ELIO_MOVE] Coordinator: Item ${receipt.moveOpId} uncertain');
        lastErrorReason = reason;
        lastItemErrors[receipt.receiptId] = reason;
        await receiptStore.updateState(
          receipt.receiptId,
          MoveState.uncertain,
          reason: reason,
          isDryRun: isDryRun,
        );
        results[receipt.receiptId] = MoveState.uncertain;
      }
    }

    return results;
  }

  /// Reconciles an interrupted Move operation left in an uncertain or pending state.
  /// Never re-dispatches a trash request; only queries MediaStore to determine actual status.
  Future<MoveState> reconcileUnfinishedMove({
    required String receiptId,
    bool isDryRun = true,
  }) async {
    await receiptStore.init();
    final entry = receiptStore.entries[receiptId];
    if (entry == null) return MoveState.failed;

    final currentState = entry.stateMachine.current;

    // If still in deletionPending, user authorization was never completed -> source preserved
    if (currentState == MoveState.deletionPending) {
      await receiptStore.updateState(
        receiptId,
        MoveState.sourceRetained,
        reason: 'Reconciled interrupted session: user authorization was not granted',
        isDryRun: isDryRun,
      );
      return MoveState.sourceRetained;
    }

    // Authorized: the request may or may not have left. Requested/uncertain:
    // the system dialog may have run. Only MediaStore can tell.
    if (currentState == MoveState.deletionAuthorized) {
      await receiptStore.updateState(
        receiptId,
        MoveState.uncertain,
        reason: 'Interrupted after authorization; checking MediaStore',
        isDryRun: isDryRun,
      );
    }
    if (currentState == MoveState.deletionAuthorized ||
        currentState == MoveState.deletionRequested ||
        currentState == MoveState.uncertain) {
      final status = await backend.queryItemStatus(
        entry.receipt.sourceUri,
        entry.receipt.sourceMediaId,
      );

      if (status.isTrashed || status.outcome == AndroidMoveItemOutcome.trashed) {
        final target = isDryRun ? MoveState.dryRunSuccess : MoveState.moved;
        await receiptStore.updateState(
          receiptId,
          target,
          reason: 'Reconciliation confirmed item is in MediaStore trash',
          isDryRun: isDryRun,
        );
        return target;
      } else if (status.outcome == AndroidMoveItemOutcome.active) {
        await receiptStore.updateState(
          receiptId,
          MoveState.sourceRetained,
          reason: 'Reconciliation confirmed item is still active in MediaStore',
          isDryRun: isDryRun,
        );
        return MoveState.sourceRetained;
      } else {
        // Status remains indeterminate
        await receiptStore.updateState(
          receiptId,
          MoveState.uncertain,
          reason: 'Reconciliation inconclusive: item status could not be verified',
          isDryRun: isDryRun,
        );
        return MoveState.uncertain;
      }
    }

    return currentState;
  }

  /// Settles every Move the journal left unfinished (app killed, phone
  /// restarted). Never dispatches anything; see [reconcileUnfinishedMove].
  Future<MoveReconcileSummary> reconcileAll({bool isDryRun = false}) async {
    await receiptStore.init();
    final trashed = <String>[], retained = <String>[], uncertain = <String>[];
    for (final entry in receiptStore.getUnfinishedEntries()) {
      final name = entry.receipt.sourceName;
      final state = await reconcileUnfinishedMove(
        receiptId: entry.receipt.receiptId,
        isDryRun: isDryRun,
      );
      switch (state) {
        case MoveState.moved || MoveState.dryRunSuccess:
          trashed.add(name);
        case MoveState.sourceRetained:
          retained.add(name);
        default:
          uncertain.add(name);
      }
    }
    return MoveReconcileSummary(
      trashed: trashed,
      retained: retained,
      uncertain: uncertain,
    );
  }
}
