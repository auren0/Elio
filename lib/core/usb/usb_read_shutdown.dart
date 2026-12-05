import 'dart:async';

enum UsbReadCleanup { complete, aborted, terminated, unresponsive }

abstract class UsbReadRecoveryAware {
  UsbReadCleanup? get lastReadCleanup;
}

/// Exit codes shared with resource_cancellation.h. Only a completed resource
/// tail is clean; an acknowledged abort is not proof that a PTP driver recovered.
const usbReadCancelledClean = 4;
const usbReadCancelledAborted = 5;

Future<UsbReadCleanup> stopUsbRead({
  required Future<int> exitCode,
  required Future<void> Function() signal,
  required void Function() terminate,
  Duration grace = const Duration(seconds: 2),
  Duration terminationDeadline = const Duration(seconds: 1),
}) async {
  try {
    // Include signaling in the deadline, not just the process exit wait.
    final code = await Future.any<int>([
      exitCode,
      (() async {
        await signal();
        return await exitCode;
      })(),
    ]).timeout(grace);
    return code == 0 || code == usbReadCancelledClean
        ? UsbReadCleanup.complete
        : UsbReadCleanup.aborted;
  } catch (_) {
    try {
      terminate();
    } catch (_) {
      /* Exit observation below remains bounded. */
    }
    try {
      await exitCode.timeout(terminationDeadline);
      return UsbReadCleanup.terminated;
    } catch (_) {
      return UsbReadCleanup.unresponsive;
    }
  }
}
