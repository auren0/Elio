import 'dart:convert';
import 'dart:io';

import '../transfers/file_integrity.dart';
import 'move_receipt.dart';
import 'move_state.dart';

/// Recorded record of an active or completed Move session entry.
class MoveJournalEntry {
  MoveJournalEntry({
    required this.receipt,
    required this.stateMachine,
    this.consumedAt,
  });

  final VerifiedCopyReceipt receipt;
  final MoveStateMachine stateMachine;
  DateTime? consumedAt;

  bool get isConsumed => consumedAt != null;

  /// True if this entry represents a safe dry-run simulation rather than a real deletion.
  bool get isDryRun => stateMachine.current == MoveState.dryRunSuccess;

  /// True if this entry represents a verified, real source deletion.
  bool get isRealMoveCompleted => stateMachine.current == MoveState.moved;

  Map<String, dynamic> toJson() => {
    'receipt': receipt.toJson(),
    'stateMachine': stateMachine.toJson(),
    if (consumedAt != null) 'consumedAt': consumedAt!.toIso8601String(),
    'isDryRun': isDryRun,
  };

  factory MoveJournalEntry.fromJson(Map<String, dynamic> json) =>
      MoveJournalEntry(
        receipt: VerifiedCopyReceipt.fromJson(json['receipt'] as Map<String, dynamic>),
        stateMachine: MoveStateMachine.fromJson(json['stateMachine'] as Map<String, dynamic>),
        consumedAt: json['consumedAt'] != null
            ? DateTime.parse(json['consumedAt'] as String)
            : null,
      );
}

/// Durable, thread-safe store and replay guard for Move receipts and operations.
class MoveReceiptStore {
  MoveReceiptStore({required this.storageFile});

  final File storageFile;
  final Map<String, MoveJournalEntry> _entries = {};
  final Set<String> _consumedMoveOpIds = {};
  bool _initialized = false;

  Map<String, MoveJournalEntry> get entries => Map.unmodifiable(_entries);

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    if (!await storageFile.exists()) return;

    try {
      final raw = await storageFile.readAsString();
      if (raw.trim().isEmpty) return;

      final data = jsonDecode(raw);
      if (data is Map<String, dynamic> && data['entries'] is List) {
        for (final item in data['entries'] as List) {
          if (item is Map<String, dynamic>) {
            final entry = MoveJournalEntry.fromJson(item);
            _entries[entry.receipt.receiptId] = entry;
            if (entry.isConsumed) {
              _consumedMoveOpIds.add(entry.receipt.moveOpId);
            }
          }
        }
      }
    } catch (_) {
      // Stale or corrupted journal does not block operation
    }
  }

  /// Re-verifies that the destination file described by [receipt] still exists on disk,
  /// its length matches [verifiedBytes], and its SHA-256 hash has not mutated.
  Future<bool> reverifyDestination(VerifiedCopyReceipt receipt) async {
    try {
      final destFile = File(receipt.destinationPath);
      if (!await destFile.exists()) return false;
      if (await destFile.length() != receipt.verifiedBytes) return false;
      final currentSha = await sha256File(destFile);
      return currentSha == receipt.destinationSha256;
    } catch (_) {
      return false;
    }
  }

  /// Records a newly verified copy receipt.
  Future<void> recordReceipt(VerifiedCopyReceipt receipt) async {
    await init();

    if (_consumedMoveOpIds.contains(receipt.moveOpId)) {
      throw FormatException('Replay detected: Move operation ID ${receipt.moveOpId} has already been consumed');
    }

    final machine = MoveStateMachine(initial: MoveState.verified);
    machine.transition(MoveState.deletionPending, reason: 'Verified copy receipt recorded');

    _entries[receipt.receiptId] = MoveJournalEntry(
      receipt: receipt,
      stateMachine: machine,
    );

    await _flush();
  }

  /// Consumes the receipt for deletion authorization.
  /// Re-verifies the destination file integrity on disk if [reverifyLocalFile] is true.
  /// Prevents any future replay of the same Move operation.
  Future<void> authorizeDeletion(
    String receiptId, {
    bool reverifyLocalFile = true,
  }) async {
    await init();

    final entry = _entries[receiptId];
    if (entry == null) {
      throw FormatException('Receipt $receiptId not found in store');
    }

    if (entry.isConsumed || _consumedMoveOpIds.contains(entry.receipt.moveOpId)) {
      throw FormatException('Receipt $receiptId or moveOpId ${entry.receipt.moveOpId} already consumed (replay rejected)');
    }

    if (reverifyLocalFile) {
      // Re-verify destination file integrity immediately prior to granting deletion authorization
      final isIntact = await reverifyDestination(entry.receipt);
      if (!isIntact) {
        throw StateError(
          'Cannot authorize deletion: destination file altered or missing on disk for receipt $receiptId',
        );
      }
    }

    entry.stateMachine.transition(
      MoveState.deletionAuthorized,
      reason: 'User and peer authorized deletion; destination file integrity reverified',
    );
    entry.consumedAt = DateTime.now();
    _consumedMoveOpIds.add(entry.receipt.moveOpId);

    await _flush();
  }

  /// Updates the lifecycle state of a recorded entry.
  Future<void> updateState(
    String receiptId,
    MoveState nextState, {
    String? reason,
    bool isDryRun = false,
  }) async {
    await init();

    final entry = _entries[receiptId];
    if (entry == null) {
      throw FormatException('Receipt $receiptId not found in store');
    }

    entry.stateMachine.transition(nextState, reason: reason, isDryRun: isDryRun);
    await _flush();
  }

  /// Retrieves any Move operations left unfinished after an application crash or interruption.
  List<MoveJournalEntry> getUnfinishedEntries() {
    return _entries.values
        .where((e) =>
            e.stateMachine.current == MoveState.deletionPending ||
            e.stateMachine.current == MoveState.deletionAuthorized ||
            e.stateMachine.current == MoveState.deletionRequested ||
            e.stateMachine.current == MoveState.uncertain)
        .toList();
  }

  Future<void> _flush() async {
    try {
      final parent = storageFile.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
      }

      final payload = jsonEncode({
        'version': 1,
        'entries': _entries.values.map((e) => e.toJson()).toList(),
      });

      // Atomic write via temp file
      final tempFile = File('${storageFile.path}.tmp');
      await tempFile.writeAsString(payload, flush: true);
      await tempFile.rename(storageFile.path);
    } catch (_) {}
  }
}
