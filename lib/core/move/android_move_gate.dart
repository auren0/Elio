import 'package:flutter/foundation.dart';

/// Test-only activation gate strictly controlling Android Move operations.
///
/// Invariants:
/// 1. Android Move is DISABLED by default in production.
/// 2. Real MediaStore trash operations are completely inaccessible in release builds.
/// 3. In debug/profile builds, developer test mode requires explicit programmatic opt-in.
/// 4. Never enables permanent deletion.
/// 5. Never enables iPhone Move.
/// 6. Requires explicit user acknowledgment that selected disposable test media will be placed into Android Trash.
class AndroidMoveTestGate {
  AndroidMoveTestGate._();

  static bool _testModeEnabled = false;

  /// True ONLY if developer test mode has been explicitly toggled on AND the app is NOT in release mode.
  static bool get isTestModeEnabled => _testModeEnabled && !kReleaseMode;

  /// Enables or disables developer test mode.
  /// Throws [StateError] if attempted in a release build.
  static void setTestMode(bool enabled) {
    if (kReleaseMode && enabled) {
      throw StateError(
        'Security gate violation: Developer test mode cannot be enabled in public release builds.',
      );
    }
    _testModeEnabled = enabled;
  }

  /// Validates whether a real Move operation is permitted to proceed.
  /// If test mode is not active, throws [StateError].
  static void assertMoveAllowed({required bool isDryRun}) {
    if (isDryRun) return; // Dry runs are always safe and do not touch storage

    if (kReleaseMode) {
      throw StateError(
        'Security gate blocked Android Move: Real Move operations are strictly disabled in release builds.',
      );
    }

    if (!_testModeEnabled) {
      throw StateError(
        'Security gate blocked Android Move: Developer test mode is not enabled. '
        'Real MediaStore trash operations are strictly disabled in production builds.',
      );
    }
  }

  /// Warning text that must be displayed to the user before test media is processed.
  static const String testDisclaimer =
      'DEVELOPER TEST MODE: Android Move will transfer verified copies to Windows '
      'and request Android system confirmation to move selected source files to the '
      'device Trash (recoverable for 30 days). ONLY select disposable test files.';
}
