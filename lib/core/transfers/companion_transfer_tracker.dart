import 'dart:async';
import 'package:flutter/foundation.dart';
import '../usb/copy_speed.dart';

enum CompanionTransferState {
  preparing,
  awaitingApproval,
  transferring,
  verifying,
  completed,
  failed,
  cancelled,
}

class CompanionTransferProgressReport {
  const CompanionTransferProgressReport({
    required this.state,
    required this.completedFiles,
    required this.totalFiles,
    required this.transferredBytes,
    required this.totalBytes,
    required this.verifiedBytes,
    this.currentFileName,
    this.currentFileBytes = 0,
    this.currentFileTotal = 0,
    required this.elapsed,
    this.estimatedRemaining,
    this.speedBytesPerSecond,
    this.errorMessage,
  });

  final CompanionTransferState state;
  final int completedFiles;
  final int totalFiles;
  final int transferredBytes;
  final int totalBytes;
  final int verifiedBytes;
  final String? currentFileName;
  final int currentFileBytes;
  final int currentFileTotal;
  final Duration elapsed;
  final Duration? estimatedRemaining;
  final double? speedBytesPerSecond;
  final String? errorMessage;

  double get overallProgress {
    if (totalBytes <= 0) return 0.0;
    final progress = transferredBytes / totalBytes;
    return progress.clamp(0.0, 1.0);
  }

  double? get currentFileProgress {
    if (currentFileTotal <= 0) return null;
    final progress = currentFileBytes / currentFileTotal;
    return progress.clamp(0.0, 1.0);
  }
}

/// Coordinates live transfer progress tracking with throttled updates, smoothed throughput, and ETA.
class CompanionTransferTracker extends ChangeNotifier {
  CompanionTransferTracker({
    required this.totalFiles,
    required this.totalBytes,
  });

  final int totalFiles;
  final int totalBytes;

  CompanionTransferState state = CompanionTransferState.preparing;
  int completedFiles = 0;
  int verifiedBytes = 0;
  int currentFileTransferred = 0;
  int currentFileTotal = 0;
  String? currentFileName;
  String? errorMessage;

  final Stopwatch _stopwatch = Stopwatch();
  final CopySpeed _speed = CopySpeed();
  Timer? _timer;
  DateTime _lastNotifyTime = DateTime.fromMillisecondsSinceEpoch(0);

  int get transferredBytes => (verifiedBytes + currentFileTransferred).clamp(0, totalBytes);
  Duration get elapsed => _stopwatch.elapsed;
  double? get currentSpeed => (state == CompanionTransferState.transferring) ? _speed.rate(elapsed) : null;
  Duration? get estimatedRemaining {
    if (state != CompanionTransferState.transferring) return null;
    final remainingBytes = totalBytes - transferredBytes;
    return _speed.remaining(remainingBytes, elapsed);
  }

  CompanionTransferProgressReport report() => CompanionTransferProgressReport(
    state: state,
    completedFiles: completedFiles,
    totalFiles: totalFiles,
    transferredBytes: transferredBytes,
    totalBytes: totalBytes,
    verifiedBytes: verifiedBytes,
    currentFileName: currentFileName,
    currentFileBytes: currentFileTransferred,
    currentFileTotal: currentFileTotal,
    elapsed: elapsed,
    estimatedRemaining: estimatedRemaining,
    speedBytesPerSecond: currentSpeed,
    errorMessage: errorMessage,
  );

  void start() {
    _stopwatch.reset();
    _stopwatch.start();
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (state == CompanionTransferState.transferring) {
        notifyListeners();
      }
    });
  }

  void setState(CompanionTransferState newState, {String? error}) {
    state = newState;
    if (error != null) errorMessage = error;
    if (newState == CompanionTransferState.completed ||
        newState == CompanionTransferState.failed ||
        newState == CompanionTransferState.cancelled) {
      _stopwatch.stop();
      _timer?.cancel();
    }
    notifyListeners();
  }

  void startFile(String name, int size) {
    currentFileName = name;
    currentFileTotal = size;
    currentFileTransferred = 0;
    state = CompanionTransferState.transferring;
    _throttleNotify(force: true);
  }

  void updateFileProgress(int sentBytes) {
    currentFileTransferred = sentBytes;
    _speed.update(transferredBytes, elapsed);
    _throttleNotify();
  }

  void markVerifying() {
    state = CompanionTransferState.verifying;
    _throttleNotify(force: true);
  }

  void finishFile(int verifiedSize) {
    completedFiles++;
    verifiedBytes += verifiedSize;
    currentFileTransferred = 0;
    _speed.update(transferredBytes, elapsed);
    _throttleNotify(force: true);
  }

  void _throttleNotify({bool force = false}) {
    final now = DateTime.now();
    if (force || now.difference(_lastNotifyTime).inMilliseconds >= 200) {
      _lastNotifyTime = now;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _stopwatch.stop();
    super.dispose();
  }
}
