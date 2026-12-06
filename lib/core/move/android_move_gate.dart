/// Which phones may use Move.
///
/// Android: Move is a regular feature in debug and release builds. Originals
/// go to the Android Trash only through the system dialog, after the PC has
/// re-verified and locked its copies; nothing is ever deleted permanently.
///
/// iPhone: Move is not available; only Copy.
enum MoveSourcePlatform { android, iphone }

abstract final class MoveGate {
  static const iphoneUnavailable =
      'Move is not available for iPhone. Use Copy; the originals stay on the iPhone.';

  /// Throws [StateError] for platforms without Move.
  static void assertMoveAllowed(MoveSourcePlatform platform) {
    if (platform == MoveSourcePlatform.iphone) {
      throw StateError(iphoneUnavailable);
    }
  }
}
