import 'move_asset.dart';
import 'move_receipt.dart';

/// PhotoKit deletion strategy for iOS assets.
enum IosPhotoKitStrategy {
  /// Uses PHAssetChangeRequest.deleteAssets.
  /// Moves the asset to "Recently Deleted" album for 30 days.
  /// Enforces mandatory iOS modal confirmation dialog (*"Allow Elio to delete..."*).
  recentlyDeleted,
}

/// Operational capability reported by the iOS companion.
class IosMoveCapability {
  const IosMoveCapability({
    required this.supported,
    required this.strategy,
    required this.iosMajorVersion,
    required this.requiresSystemDialog,
    required this.supportsLivePhotos,
    required this.isDryRunOnly,
  });

  final bool supported;
  final IosPhotoKitStrategy strategy;
  final int iosMajorVersion;
  final bool requiresSystemDialog;
  final bool supportsLivePhotos;
  final bool isDryRunOnly;
}

/// Outcome of an iOS PhotoKit deletion attempt.
enum IosMoveOutcome {
  /// User tapped "Delete" in the iOS system confirmation modal; assets moved to Recently Deleted.
  success,

  /// User tapped "Don't Allow" / dismissed the iOS system confirmation modal.
  userDenied,

  /// Asset master is in iCloud only and was not fully cached locally.
  cloudOnlyAsset,

  /// One or more required components (e.g. Live Photo video) could not be verified.
  incompleteComponents,

  /// Network disconnect or companion app backgrounded before confirmation receipt returned.
  uncertain,

  /// PhotoKit returned an unexpected error.
  error,
}

class IosMoveExecutionResult {
  const IosMoveExecutionResult({
    required this.outcome,
    this.errorMessage,
  });

  final IosMoveOutcome outcome;
  final String? errorMessage;
}

/// Abstract contract for future iOS Companion Move operations.
abstract class IosMoveBackend {
  Future<IosMoveCapability> checkCapability();

  Future<IosMoveExecutionResult> requestDeletion({
    required VerifiedCopyReceipt receipt,
    required MoveSourceAsset asset,
    required bool isDryRun,
  });

  Future<bool> verifyAbsence(String localIdentifier);
}

/// Testable dry-run backend for future iOS Companion Move logic.
/// Operates on Windows and Android without requiring macOS or Xcode.
class IosMoveDryRunBackend implements IosMoveBackend {
  IosMoveDryRunBackend({
    this.simulatedOutcome = IosMoveOutcome.success,
    this.simulatedError,
    this.assetAbsent = true,
  });

  IosMoveOutcome simulatedOutcome;
  String? simulatedError;
  bool assetAbsent;

  final List<String> dryRunLog = [];

  @override
  Future<IosMoveCapability> checkCapability() async {
    return const IosMoveCapability(
      supported: true,
      strategy: IosPhotoKitStrategy.recentlyDeleted,
      iosMajorVersion: 17,
      requiresSystemDialog: true,
      supportsLivePhotos: true,
      isDryRunOnly: true,
    );
  }

  @override
  Future<IosMoveExecutionResult> requestDeletion({
    required VerifiedCopyReceipt receipt,
    required MoveSourceAsset asset,
    required bool isDryRun,
  }) async {
    if (!isDryRun) {
      throw StateError(
        'Security violation: IosMoveDryRunBackend cannot execute real deletion. isDryRun must be true.',
      );
    }

    dryRunLog.add(
      '[DRY RUN] iOS requestDeletion for: ${asset.identifier} (livePhoto: ${asset.isLivePhoto}, components: ${asset.components.length})',
    );

    if (asset.isCloudPlaceholder) {
      return const IosMoveExecutionResult(
        outcome: IosMoveOutcome.cloudOnlyAsset,
        errorMessage: 'Original master is stored in iCloud and not downloaded locally',
      );
    }

    if (asset.isLivePhoto && asset.components.length < 2) {
      return const IosMoveExecutionResult(
        outcome: IosMoveOutcome.incompleteComponents,
        errorMessage: 'Live Photo video component is missing; cannot safely delete photo master',
      );
    }

    return IosMoveExecutionResult(
      outcome: simulatedOutcome,
      errorMessage: simulatedError,
    );
  }

  @override
  Future<bool> verifyAbsence(String localIdentifier) async {
    return assetAbsent && simulatedOutcome == IosMoveOutcome.success;
  }
}
