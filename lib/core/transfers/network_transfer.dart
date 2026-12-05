import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'file_integrity.dart';
import 'receive_file.dart';
import 'transfer_file.dart';

const _maxHeader = 4096;
const _chunkSize = 64 * 1024;
const _idleTimeout = Duration(seconds: 30);
const _approvalTimeout = Duration(minutes: 2);

class TransferRejected implements Exception {}

/// Credentials and pinned peer identity must be provisioned by a trusted channel.
class TransferIdentity {
  TransferIdentity({
    required List<int> certificate,
    required List<int> privateKey,
    required List<int> trustedCa,
    required this.peerSha256,
    this.privateKeyPem,
    this.certificatePem,
    this.ownFingerprint,
  }) : context = SecurityContext(withTrustedRoots: false) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(peerSha256)) {
      throw ArgumentError('Expected a SHA-256 certificate fingerprint');
    }
    context.useCertificateChainBytes(certificate);
    context.usePrivateKeyBytes(privateKey);
    context.setTrustedCertificatesBytes(trustedCa);
  }
  final SecurityContext context;
  final String peerSha256;
  final String? privateKeyPem;
  final String? certificatePem;
  final String? ownFingerprint;

  void verify(SecureSocket socket) {
    final certificate = socket.peerCertificate;
    if (certificate == null ||
        sha256.convert(certificate.der).toString() != peerSha256) {
      throw const HandshakeException('Peer certificate fingerprint mismatch');
    }
  }
}

/// Cancellation closes the active socket so a stalled read or write also ends.
class NetworkCancellation {
  bool _cancelled = false;
  SecureSocket? _socket;
  final Completer<void> _cancelledSignal = Completer<void>();
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledSignal.complete();
    _socket?.destroy();
  }

  void _attach(SecureSocket socket) {
    if (_cancelled) {
      socket.destroy();
      throw TransferCancelled();
    }
    if (_socket != null) {
      socket.destroy();
      throw StateError('Cancellation token is already in use');
    }
    _socket = socket;
  }

  void _check() {
    if (_cancelled) throw TransferCancelled();
  }

  void _detach() {
    _socket = null;
  }
}

class _SocketReader {
  _SocketReader(SecureSocket socket) : _iterator = StreamIterator(socket);
  final StreamIterator<Uint8List> _iterator;
  Uint8List _buffer = Uint8List(0);
  int _offset = 0;

  Future<Uint8List> read(int maximum, {Duration timeout = _idleTimeout}) async {
    while (_offset == _buffer.length) {
      if (!await _iterator.moveNext().timeout(timeout)) {
        throw const FormatException('Connection interrupted');
      }
      _buffer = _iterator.current;
      _offset = 0;
    }
    final count = (_buffer.length - _offset).clamp(0, maximum);
    final result = Uint8List.sublistView(_buffer, _offset, _offset + count);
    _offset += count;
    return result;
  }

  Future<Uint8List> exact(int size, {Duration timeout = _idleTimeout}) async {
    final result = Uint8List(size);
    var offset = 0;
    while (offset < size) {
      final part = await read(size - offset, timeout: timeout);
      result.setRange(offset, offset + part.length, part);
      offset += part.length;
    }
    return result;
  }

  Stream<List<int>> body(int length) async* {
    var remaining = length;
    while (remaining > 0) {
      final data = await read(remaining.clamp(0, _chunkSize));
      remaining -= data.length;
      yield data;
    }
  }
}

/// One TLS connection carries one file: 4-byte big-endian JSON length,
/// UTF-8 JSON {version,name,size,sha256}, a one-byte acceptance (2) or rejection
/// (0), exactly size bytes, then a one-byte success acknowledgement (1).
/// Version 2 requires explicit per-file receiver approval before sending data.
class NetworkTransfer {
  static Future<SecureServerSocket> bind({
    required InternetAddress address,
    required int port,
    required TransferIdentity identity,
  }) => SecureServerSocket.bind(
    address,
    port,
    identity.context,
    requireClientCertificate: true,
  );

  static Future<File> receive({
    required SecureSocket socket,
    required TransferIdentity identity,
    required Directory destination,
    required int maxBytes,
    required Future<bool> Function(TransferFile) onOffer,
    NetworkCancellation? cancellation,
    void Function(int, int)? onProgress,
  }) async {
    cancellation?._attach(socket);
    try {
      if (maxBytes < 0) throw ArgumentError.value(maxBytes, 'maxBytes');
      identity.verify(socket);
      final reader = _SocketReader(socket);
      final length = ByteData.sublistView(await reader.exact(4)).getUint32(0);
      if (length == 0 || length > _maxHeader) {
        throw const FormatException('Invalid header length');
      }
      final dynamic value = jsonDecode(utf8.decode(await reader.exact(length)));
      if (value is! Map<String, dynamic> ||
          value['version'] != 2 ||
          value['name'] is! String ||
          value['size'] is! int ||
          value['sha256'] is! String) {
        throw const FormatException('Invalid transfer metadata');
      }
      final metadata = TransferFile(
        name: value['name'] as String,
        size: value['size'] as int,
        sha256: value['sha256'] as String,
      );
      if (metadata.size > maxBytes) {
        throw const FormatException('File exceeds size limit');
      }
      final approval = onOffer(metadata).timeout(_approvalTimeout);
      final accepted = cancellation == null
          ? await approval
          : await Future.any<bool>([
              approval,
              cancellation._cancelledSignal.future.then(
                (_) => throw TransferCancelled(),
              ),
            ]);
      cancellation?._check();
      socket.add([accepted ? 2 : 0]);
      await socket.flush().timeout(_idleTimeout);
      if (!accepted) throw TransferRejected();
      final file = await receiveFile(
        directory: destination,
        metadata: metadata,
        bytes: reader.body(metadata.size),
        isCancelled: () => cancellation?._cancelled ?? false,
        onProgress: onProgress,
      );
      socket.add([1]);
      await socket.flush().timeout(_idleTimeout);
      return file;
    } catch (_) {
      if (cancellation?._cancelled ?? false) throw TransferCancelled();
      rethrow;
    } finally {
      cancellation?._detach();
      socket.destroy();
    }
  }

  static Future<void> send({
    required String host,
    required int port,
    required TransferIdentity identity,
    required File file,
    required String name,
    String? tlsServerName,
    NetworkCancellation? cancellation,
    void Function(int, int)? onProgress,
  }) async {
    cancellation?._check();
    final size = await file.length();
    final hash = await sha256File(file, checkCancelled: cancellation?._check);
    final metadata = TransferFile(name: name, size: size, sha256: hash);
    cancellation?._check();
    final header = utf8.encode(
      jsonEncode({
        'version': 2,
        'name': metadata.name,
        'size': metadata.size,
        'sha256': metadata.sha256,
      }),
    );
    if (header.length > _maxHeader) {
      throw const FormatException('Header too large');
    }
    final SecureSocket socket;
    if (tlsServerName == null) {
      socket = await SecureSocket.connect(
        host,
        port,
        context: identity.context,
        timeout: _idleTimeout,
      );
    } else {
      final raw = await Socket.connect(host, port, timeout: _idleTimeout);
      try {
        socket = await SecureSocket.secure(
          raw,
          host: tlsServerName,
          context: identity.context,
        ).timeout(_idleTimeout);
      } catch (_) {
        raw.destroy();
        rethrow;
      }
    }
    cancellation?._attach(socket);
    RandomAccessFile? input;
    try {
      identity.verify(socket);
      final prefix = ByteData(4)..setUint32(0, header.length);
      socket.add(prefix.buffer.asUint8List());
      socket.add(header);
      await socket.flush().timeout(_idleTimeout);
      final reader = _SocketReader(socket);
      final response = await reader.exact(
        1,
        timeout: _approvalTimeout + const Duration(seconds: 5),
      );
      if (response[0] == 0) throw TransferRejected();
      if (response[0] != 2) {
        throw const FormatException('Invalid approval response');
      }
      input = await file.open();
      var sent = 0;
      while (sent < size) {
        cancellation?._check();
        final data = await input.read((size - sent).clamp(0, _chunkSize));
        if (data.isEmpty) {
          throw const FormatException('Source file changed during transfer');
        }
        socket.add(data);
        await socket.flush().timeout(_idleTimeout);
        sent += data.length;
        onProgress?.call(sent, size);
      }
      final ack = await reader.exact(1);
      if (ack[0] != 1) throw const FormatException('Transfer not acknowledged');
    } catch (_) {
      if (cancellation?._cancelled ?? false) throw TransferCancelled();
      rethrow;
    } finally {
      await input?.close();
      cancellation?._detach();
      socket.destroy();
    }
  }
}
