import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'android_companion_transfer.dart';
import 'companion_batch_manifest.dart';
import 'network_transfer.dart';

enum ListenerPhase { stopped, starting, listening, stopping, failed }

typedef CompanionBinder = Future<SecureServerSocket> Function({
  required InternetAddress address,
  required int port,
  required TransferIdentity identity,
});

/// Owns the desktop receiver socket and exposes its real state to the UI.
/// The status is only `listening` after the socket has bound successfully.
class CompanionReceiverController extends ChangeNotifier {
  CompanionReceiverController({
    required this.identityProvider,
    required this.approve,
    required this.replayGuard,
    this.bind = AndroidCompanionTransfer.bind,
    this.onReceipt,
    this.onTransferError,
    this.onProgress,
    this.onItemStart,
    this.maxBytes = 4 * 1024 * 1024 * 1024,
    this.approveBatch,
    this.strictPerFileApproval = false,
  });

  final Future<TransferIdentity> Function() identityProvider;
  final Future<bool> Function(CompanionItem) approve;
  final CompanionReplayGuard replayGuard;
  final CompanionBinder bind;
  final void Function(CompanionReceipt)? onReceipt;
  final void Function(Object)? onTransferError;
  final void Function(int received, int total)? onProgress;
  final void Function(CompanionItem)? onItemStart;
  final int maxBytes;
  final Future<bool> Function(CompanionBatchManifest)? approveBatch;
  bool strictPerFileApproval;
  CompanionBatchApproval? currentBatchApproval;

  ListenerPhase phase = ListenerPhase.stopped;
  String? address;
  int? port;
  String? destinationPath;
  Object? error;

  SecureServerSocket? _server;
  StreamSubscription<SecureSocket>? _subscription;
  TransferIdentity? _identity;
  Directory? _destination;
  CompanionCancellation? _active;
  int _generation = 0;
  bool _disposed = false;

  bool get isActive =>
      phase == ListenerPhase.starting ||
      phase == ListenerPhase.listening ||
      phase == ListenerPhase.stopping;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<bool> start({
    required InternetAddress bindAddress,
    required int port,
    required Directory destination,
  }) async {
    if (phase == ListenerPhase.starting ||
        phase == ListenerPhase.listening ||
        phase == ListenerPhase.stopping) {
      return false;
    }
    final generation = ++_generation;
    phase = ListenerPhase.starting;
    error = null;
    address = bindAddress.address;
    this.port = port;
    destinationPath = destination.path;
    _notify();
    SecureServerSocket? listener;
    try {
      final identity = await identityProvider();
      if (generation != _generation) return false;
      AndroidCompanionTransfer.cleanStaleCompanionStaging(destination);
      listener = await bind(
        address: bindAddress,
        port: port,
        identity: identity,
      );
      if (generation != _generation) {
        await listener.close();
        return false;
      }
      _identity = identity;
      _destination = destination;
      _server = listener;
      address = listener.address.address;
      this.port = listener.port;
      _subscription = listener.listen(
        _handleSocket,
        onError: _handleServerError,
      );
      phase = ListenerPhase.listening;
      _notify();
      return true;
    } catch (failure) {
      await listener?.close();
      if (generation != _generation) return false;
      _server = null;
      _subscription = null;
      _identity = null;
      _destination = null;
      phase = ListenerPhase.failed;
      error = failure;
      _notify();
      return false;
    }
  }

  Future<void> stop() async {
    _generation++;
    if (phase == ListenerPhase.stopped &&
        _server == null &&
        _subscription == null &&
        _active == null) {
      return;
    }
    phase = ListenerPhase.stopping;
    _notify();
    _active?.cancel();
    _active = null;
    currentBatchApproval?.cancel();
    currentBatchApproval = null;
    await _subscription?.cancel();
    _subscription = null;
    await _server?.close();
    _server = null;
    _identity = null;
    _destination = null;
    destinationPath = null;
    address = null;
    port = null;
    error = null;
    phase = ListenerPhase.stopped;
    _notify();
  }

  void _handleServerError(Object failure) {
    if (phase == ListenerPhase.listening) {
      phase = ListenerPhase.failed;
      error = failure;
      _notify();
    }
  }

  void _handleSocket(SecureSocket socket) {
    final identity = _identity;
    final destination = _destination;
    if (phase != ListenerPhase.listening ||
        identity == null ||
        destination == null ||
        _active != null) {
      socket.destroy();
      return;
    }
    final cancellation = CompanionCancellation();
    _active = cancellation;
    unawaited(() async {
      try {
        final receipt = await AndroidCompanionTransfer.receive(
          socket: socket,
          identity: identity,
          destination: destination,
          maxBytes: maxBytes,
          replayGuard: replayGuard,
          approve: approve,
          cancellation: cancellation,
          onProgress: onProgress,
          batchApproval: currentBatchApproval,
          approveBatch: approveBatch,
          onBatchApproved: (approval) {
            currentBatchApproval = approval;
          },
          onItemStart: onItemStart,
          strictPerFileApproval: strictPerFileApproval,
        );
        if (currentBatchApproval != null &&
            currentBatchApproval!.remainingCount == 0) {
          currentBatchApproval = null;
        }
        onReceipt?.call(receipt);
      } on CompanionConnectionClosedEarly {
        // The sender's availability check (or a dropped link): no request was
        // made, so there is nothing to report.
      } catch (failure) {
        currentBatchApproval?.cancel();
        currentBatchApproval = null;
        onTransferError?.call(failure);
      } finally {
        if (identical(_active, cancellation)) _active = null;
      }
    }());
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _active?.cancel();
    _active = null;
    currentBatchApproval?.cancel();
    currentBatchApproval = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_server?.close());
    _server = null;
    super.dispose();
  }
}
