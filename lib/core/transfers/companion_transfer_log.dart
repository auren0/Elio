import 'package:flutter/foundation.dart';

enum CompanionLogStatus {
  success,
  failed,
  cancelled,
  unattempted,
}

class CompanionLogEntry {
  CompanionLogEntry({
    required this.name,
    required this.size,
    required this.status,
    required this.timestamp,
    this.sha256,
    this.savedPath,
    this.error,
    this.elapsed,
  });

  final String name;
  final int size;
  final CompanionLogStatus status;
  final DateTime timestamp;
  final String? sha256;
  final String? savedPath;
  final String? error;
  final Duration? elapsed;
}

class CompanionTransferLogSession {
  CompanionTransferLogSession({
    required this.sessionId,
    required this.peerDeviceName,
    required this.startedAt,
    this.isReceiver = false,
    this.totalPlannedFiles = 0,
    this.totalPlannedBytes = 0,
  });

  final String sessionId;
  final String peerDeviceName;
  final DateTime startedAt;
  final bool isReceiver;
  int totalPlannedFiles;
  int totalPlannedBytes;
  DateTime? completedAt;

  final List<CompanionLogEntry> entries = [];

  void add(CompanionLogEntry entry) {
    entries.add(entry);
    CompanionTransferLogStore.instance.notifyUpdated();
  }

  void markCompleted() {
    completedAt = DateTime.now();
    CompanionTransferLogStore.instance.notifyUpdated();
  }

  Duration get duration => (completedAt ?? DateTime.now()).difference(startedAt);
  bool get isCompleted => completedAt != null;

  int get totalFiles => entries.length > totalPlannedFiles ? entries.length : (totalPlannedFiles > 0 ? totalPlannedFiles : entries.length);
  int get actualFilesCount => entries.length;
  int get successfulCount => entries.where((e) => e.status == CompanionLogStatus.success).length;
  int get failedCount => entries.where((e) => e.status == CompanionLogStatus.failed).length;
  int get cancelledCount => entries.where((e) => e.status == CompanionLogStatus.cancelled).length;
  int get totalBytes => entries.fold(0, (sum, e) => sum + e.size);
  int get verifiedBytes => entries
      .where((e) => e.status == CompanionLogStatus.success)
      .fold(0, (sum, e) => sum + e.size);
}

/// In-memory store of transfer logs for the current app session with bounded retention.
class CompanionTransferLogStore extends ChangeNotifier {
  CompanionTransferLogStore._();
  static final CompanionTransferLogStore instance = CompanionTransferLogStore._();

  static const int maxSessions = 100;
  final List<CompanionTransferLogSession> _sessions = [];

  List<CompanionTransferLogSession> get sessions => List.unmodifiable(_sessions);

  CompanionTransferLogSession startSession({
    required String sessionId,
    required String peerDeviceName,
    bool isReceiver = false,
    int totalPlannedFiles = 0,
    int totalPlannedBytes = 0,
  }) {
    while (_sessions.length >= maxSessions) {
      _sessions.removeAt(0);
    }
    final session = CompanionTransferLogSession(
      sessionId: sessionId,
      peerDeviceName: peerDeviceName,
      startedAt: DateTime.now(),
      isReceiver: isReceiver,
      totalPlannedFiles: totalPlannedFiles,
      totalPlannedBytes: totalPlannedBytes,
    );
    _sessions.add(session);
    notifyListeners();
    return session;
  }

  void notifyUpdated() {
    notifyListeners();
  }

  void clear() {
    _sessions.clear();
    notifyListeners();
  }
}
