import 'dart:async';
import 'dart:io';

import 'network_transfer.dart';
import 'transfer_file.dart';

/// A single-peer listener. The identity must already be securely paired.
class ReceivingService {
  ReceivingService._(
    this._server,
    this.identity,
    this.destination,
    this.maxBytes,
    this.onOffer,
    this.onProgress,
    this.onComplete,
    this.onError,
  ) {
    _subscription = _server.listen(_accept, onError: _reportError);
  }

  static Future<ReceivingService> start({
    required InternetAddress address,
    required int port,
    required TransferIdentity identity,
    required Directory destination,
    required int maxBytes,
    required Future<bool> Function(TransferFile) onOffer,
    void Function(int received, int total)? onProgress,
    void Function(File file)? onComplete,
    required void Function(Object error, StackTrace stack) onError,
  }) async {
    if (maxBytes < 0) throw ArgumentError.value(maxBytes, 'maxBytes');
    if (!await destination.exists()) {
      throw FileSystemException(
        'Destination directory does not exist',
        destination.path,
      );
    }
    final server = await NetworkTransfer.bind(
      address: address,
      port: port,
      identity: identity,
    );
    return ReceivingService._(
      server,
      identity,
      destination,
      maxBytes,
      onOffer,
      onProgress,
      onComplete,
      onError,
    );
  }

  final SecureServerSocket _server;
  final TransferIdentity identity;
  final Directory destination;
  final int maxBytes;
  final Future<bool> Function(TransferFile) onOffer;
  final void Function(int received, int total)? onProgress;
  final void Function(File file)? onComplete;
  final void Function(Object error, StackTrace stack) onError;
  late final StreamSubscription<SecureSocket> _subscription;
  NetworkCancellation? _cancellation;
  Future<void>? _active;
  bool _stopping = false;

  int get port => _server.port;

  void _reportError(Object error, StackTrace stack) {
    if (!_stopping) onError(error, stack);
  }

  void _accept(SecureSocket socket) {
    if (_stopping || _active != null) {
      socket.destroy();
      return;
    }
    final cancellation = NetworkCancellation();
    _cancellation = cancellation;
    _active = _receive(socket, cancellation);
  }

  Future<void> _receive(
    SecureSocket socket,
    NetworkCancellation cancellation,
  ) async {
    try {
      final file = await NetworkTransfer.receive(
        socket: socket,
        identity: identity,
        destination: destination,
        maxBytes: maxBytes,
        onOffer: onOffer,
        cancellation: cancellation,
        onProgress: onProgress,
      );
      if (!_stopping) onComplete?.call(file);
    } catch (error, stack) {
      _reportError(error, stack);
    } finally {
      _cancellation = null;
      _active = null;
    }
  }

  void cancelTransfer() => _cancellation?.cancel();

  Future<void> stop() async {
    if (_stopping) return;
    _stopping = true;
    _cancellation?.cancel();
    await _subscription.cancel();
    await _server.close();
    await _active;
  }
}
