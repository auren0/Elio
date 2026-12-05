/// States and deterministic transition rules for a durable, non-destructive Move operation.
library;

/// Explicit states of the Move lifecycle across source, transport, and destination.
enum MoveState {
  /// The source media item has been selected and validated for transfer.
  selected,

  /// Media bytes are actively streaming from source to staging.
  copying,

  /// Stream transmission has finished; staging payload is complete on disk.
  copied,

  /// Complete destination copy is published and independently verified via SHA-256.
  verified,

  /// Verified destination receipt is bound to source; pending user authorization.
  deletionPending,

  /// Explicit Move authorization granted by user and verified against peer binding.
  deletionAuthorized,

  /// Deletion / trash request dispatched to phone operating system backend.
  deletionRequested,

  /// System-mediated deletion confirmed by phone OS and source absence verified.
  /// Strictly reserved for confirmed real deletions. Never reachable in dry-run mode.
  moved,

  /// Dry-run simulation completed successfully. The source media remains 100% untouched.
  /// Terminal state distinguishing safe dry-runs from real deletions.
  dryRunSuccess,

  /// Deletion was denied, aborted, cancelled, or not requested; source original is intact.
  sourceRetained,

  /// Transfer or verification encountered an explicit permanent failure.
  failed,

  /// Network dropped, app crashed, or backend timed out during deletion; status unknown.
  uncertain,
}

/// A recorded state change with timestamp and optional diagnostic context.
class MoveStateTransition {
  const MoveStateTransition({
    required this.from,
    required this.to,
    required this.timestamp,
    this.reason,
  });

  final MoveState from;
  final MoveState to;
  final DateTime timestamp;
  final String? reason;

  Map<String, dynamic> toJson() => {
    'from': from.name,
    'to': to.name,
    'timestamp': timestamp.toIso8601String(),
    if (reason != null) 'reason': reason,
  };

  factory MoveStateTransition.fromJson(Map<String, dynamic> json) =>
      MoveStateTransition(
        from: MoveState.values.byName(json['from'] as String),
        to: MoveState.values.byName(json['to'] as String),
        timestamp: DateTime.parse(json['timestamp'] as String),
        reason: json['reason'] as String?,
      );
}

/// Deterministic state machine governing Move operations.
/// Enforces all Move invariants:
/// 1. Source is never eligible for deletion before complete destination copy is verified.
/// 2. Deletion cannot be requested without explicit verified authorization.
/// 3. Cancellation, denial, or verification failure always preserves the source.
/// 4. Uncertain deletion outcomes are never reported as successful Move.
class MoveStateMachine {
  MoveStateMachine({MoveState initial = MoveState.selected})
    : _current = initial,
      _history = [
        MoveStateTransition(
          from: initial,
          to: initial,
          timestamp: DateTime.now(),
          reason: 'Initial state',
        ),
      ];

  MoveState _current;
  final List<MoveStateTransition> _history;

  MoveState get current => _current;
  List<MoveStateTransition> get history => List.unmodifiable(_history);

  bool get isTerminal =>
      _current == MoveState.moved ||
      _current == MoveState.dryRunSuccess ||
      _current == MoveState.sourceRetained ||
      _current == MoveState.failed;

  /// Validates whether a transition from [from] to [to] is permitted.
  static bool isValidTransition(MoveState from, MoveState to) {
    if (from == to) return true;

    // Terminal states cannot transition to anything else
    if (from == MoveState.moved ||
        from == MoveState.dryRunSuccess ||
        from == MoveState.sourceRetained ||
        from == MoveState.failed) {
      return false;
    }

    return switch (from) {
      MoveState.selected =>
        to == MoveState.copying ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed,

      MoveState.copying =>
        to == MoveState.copied ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed,

      MoveState.copied =>
        to == MoveState.verified ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed,

      MoveState.verified =>
        to == MoveState.deletionPending ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed,

      MoveState.deletionPending =>
        to == MoveState.deletionAuthorized ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed,

      MoveState.deletionAuthorized =>
        to == MoveState.deletionRequested ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed ||
            to == MoveState.uncertain,

      MoveState.deletionRequested =>
        to == MoveState.moved ||
            to == MoveState.dryRunSuccess ||
            to == MoveState.sourceRetained ||
            to == MoveState.uncertain ||
            to == MoveState.failed,

      MoveState.uncertain =>
        to == MoveState.moved ||
            to == MoveState.dryRunSuccess ||
            to == MoveState.sourceRetained ||
            to == MoveState.failed,

      _ => false,
    };
  }

  /// Attempts to transition to [nextState].
  /// Throws [StateError] if the transition violates Move invariants.
  void transition(MoveState nextState, {String? reason, bool isDryRun = false}) {
    if (!isValidTransition(_current, nextState)) {
      throw StateError(
        'Invalid Move state transition: cannot transition from ${_current.name} to ${nextState.name}'
        '${reason != null ? " (reason: $reason)" : ""}',
      );
    }

    if (nextState == MoveState.moved && isDryRun) {
      throw StateError(
        'Security violation: Cannot transition to MoveState.moved during dry-run simulation. '
        'Use MoveState.dryRunSuccess instead.',
      );
    }

    if (nextState == MoveState.dryRunSuccess && !isDryRun) {
      throw StateError(
        'Security violation: Cannot transition to MoveState.dryRunSuccess during real Move execution. '
        'isDryRun must be true.',
      );
    }

    final from = _current;
    _current = nextState;
    _history.add(
      MoveStateTransition(
        from: from,
        to: nextState,
        timestamp: DateTime.now(),
        reason: reason,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'current': _current.name,
    'history': _history.map((t) => t.toJson()).toList(),
  };

  factory MoveStateMachine.fromJson(Map<String, dynamic> json) {
    final machine = MoveStateMachine(
      initial: MoveState.values.byName(json['current'] as String),
    );
    if (json['history'] is List) {
      machine._history.clear();
      for (final item in json['history'] as List) {
        if (item is Map<String, dynamic>) {
          machine._history.add(MoveStateTransition.fromJson(item));
        }
      }
    }
    return machine;
  }
}
