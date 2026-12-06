import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import '../move/move_receipt.dart';
import 'companion_batch_manifest.dart';
import 'file_integrity.dart';
import 'network_transfer.dart';
import 'receive_file.dart';
import 'transfer_file.dart';

const _timeout = Duration(seconds: 30);

// A reachable receiver answers a TCP connect at once and finishes the TLS
// handshake in well under a second on a LAN, so waiting 30 s for either only
// makes a missing receiver look like a hang.
const _connectTimeout = Duration(seconds: 8);
const _handshakeTimeout = Duration(seconds: 10);
const _challengeTimeout = Duration(seconds: 10);
const _probeTimeout = Duration(seconds: 4);

/// Nothing usable answered at the receiver address: Elio's receiver is not
/// running there, or the PC is unreachable. Raised before any file is read.
class ReceiverUnavailable implements Exception {
  const ReceiverUnavailable([this.cause]);
  final Object? cause;
  @override
  String toString() =>
      'Receiver unavailable${cause == null ? '' : ': $cause'}';
}

/// The receiver hung up while the sender still waited for [stage]
/// (`challenge`, `approval`, `verification` or `receipt`). Still a
/// [FormatException] with the old message, so existing handling is unchanged.
class CompanionPeerClosed extends FormatException {
  const CompanionPeerClosed(this.stage) : super('Device disconnected');
  final String stage;
}

/// A peer connected, completed TLS and left without sending a header: the
/// receiver availability check, or a phone that dropped out. Not an error.
class CompanionConnectionClosedEarly implements Exception {
  const CompanionConnectionClosedEarly();
}
const _maxHeader = 128 * 1024;
const _chunk = 64 * 1024;
/// How long a selection stays usable. Time is counted with monotonic clocks
/// only, each side on its own device: the phone from the moment of selection
/// (CompanionMediaBridge) and the receiver from the first time it sees the
/// session ([CompanionReplayGuard]). The wall-clock `expiresAt` in the header
/// is never compared with the other device's clock, so a clock set back or
/// forward cannot reject or revive an item.
const companionItemLifetime = Duration(minutes: 10);

/// Time since an arbitrary start that never jumps with the wall clock.
typedef MonotonicClock = Duration Function();
final Stopwatch _processClock = Stopwatch()..start();
Duration _processElapsed() => _processClock.elapsed;

String newCompanionId() {
  final random = Random.secure();
  return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
}

/// The URI is supplied only by the Android selection bridge, never inferred
/// from a WPD row, name, size, or digest.
class CompanionItem {
  CompanionItem({
    required this.sessionId,
    required this.itemId,
    required this.uri,
    required this.volume,
    required this.mediaId,
    required this.generation,
    required this.storeVersion,
    required this.name,
    required this.mimeType,
    required this.size,
    required this.sha256,
    required this.expiresAt,
    required this.androidApi,
  });

  final String sessionId, itemId, uri, volume, storeVersion, name, mimeType;
  final int mediaId, generation, size, expiresAt, androidApi;
  final String sha256;

  Map<String, Object> toJson() => {
    'version': 3,
    'sessionId': sessionId,
    'itemId': itemId,
    'uri': uri,
    'volume': volume,
    'mediaId': mediaId,
    'generation': generation,
    'storeVersion': storeVersion,
    'name': name,
    'mimeType': mimeType,
    'size': size,
    'sha256': sha256,
    'expiresAt': expiresAt,
    'androidApi': androidApi,
  };

  factory CompanionItem.fromJson(Object? value) {
    if (value is! Map<String, dynamic> || value['version'] != 3) {
      throw const FormatException('Unsupported companion protocol');
    }
    T field<T>(String key) {
      final data = value[key];
      if (data is! T) throw FormatException('Invalid $key');
      return data;
    }

    final result = CompanionItem(
      sessionId: field<String>('sessionId'),
      itemId: field<String>('itemId'),
      uri: field<String>('uri'),
      volume: field<String>('volume'),
      mediaId: field<int>('mediaId'),
      generation: field<int>('generation'),
      storeVersion: field<String>('storeVersion'),
      name: field<String>('name'),
      mimeType: field<String>('mimeType'),
      size: field<int>('size'),
      sha256: field<String>('sha256'),
      expiresAt: field<int>('expiresAt'),
      androidApi: field<int>('androidApi'),
    );
    result.validate();
    return result;
  }

  /// Structural checks only; expiry is enforced on monotonic clocks.
  void validate() {
    final match = RegExp(
      r'^content://media/([A-Za-z0-9_]+)/(?:(images)|(video))/media/([0-9]+)$',
    ).firstMatch(uri);
    if (androidApi < 30 ||
        match == null ||
        match[1] != volume ||
        int.tryParse(match[4]!) != mediaId ||
        mediaId < 0 ||
        generation < 0 ||
        size < 0 ||
        !RegExp(r'^[A-Za-z0-9_-]{43}=$').hasMatch(sessionId) ||
        !RegExp(r'^[A-Za-z0-9_-]{43}=$').hasMatch(itemId) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256) ||
        storeVersion.isEmpty ||
        storeVersion.length > 128 ||
        name.isEmpty ||
        name.length > 255 ||
        !(mimeType.startsWith('image/') || mimeType.startsWith('video/')) ||
        mimeType.length > 128 ||
        expiresAt <= 0) {
      throw const FormatException('Invalid or expired companion item');
    }
    if ((match[2] != null) != mimeType.startsWith('image/')) {
      throw const FormatException('Media type does not match URI');
    }
    TransferFile(name: name, size: size, sha256: sha256);
  }
}

class CompanionReceipt {
  CompanionReceipt(
    this.item,
    this.file, {
    this.senderDeviceName,
    this.moveReceipt,
  });
  final CompanionItem item;
  final File file;
  final String? senderDeviceName;
  final VerifiedCopyReceipt? moveReceipt;
}

class CompanionCancellation {
  bool cancelled = false;
  SecureSocket? _socket;
  ConnectionTask<Socket>? _connecting;
  Socket? _raw;
  final _signal = Completer<void>();
  void cancel() {
    cancelled = true;
    if (!_signal.isCompleted) _signal.complete();
    _connecting?.cancel();
    _raw?.destroy();
    _socket?.destroy();
  }

  void attachConnecting(ConnectionTask<Socket> task) {
    if (cancelled) {
      task.cancel();
      // The cancelled attempt completes with an error nobody awaits.
      unawaited(task.socket.then<void>((s) => s.destroy(), onError: (_) {}));
      throw TransferCancelled();
    }
    _connecting = task;
  }

  void attachRaw(Socket socket) {
    _connecting = null;
    if (cancelled) {
      socket.destroy();
      throw TransferCancelled();
    }
    _raw = socket;
  }

  void attach(SecureSocket socket) {
    if (cancelled) {
      socket.destroy();
      throw TransferCancelled();
    }
    _socket = socket;
  }

  void detach() {
    _socket = null;
    _raw = null;
    _connecting = null;
  }
}

class _Reader {
  _Reader(SecureSocket socket) : _iterator = StreamIterator(socket);
  final StreamIterator<Uint8List> _iterator;
  Uint8List _pending = Uint8List(0);
  int _offset = 0;

  Future<Uint8List> exact(
    int count, {
    Duration timeout = _timeout,
    String? stage,
  }) async {
    final result = Uint8List(count);
    var written = 0;
    while (written < count) {
      if (_offset == _pending.length) {
        if (!await _iterator.moveNext().timeout(timeout)) {
          if (stage != null) throw CompanionPeerClosed(stage);
          throw const FormatException('Device disconnected');
        }
        _pending = _iterator.current;
        _offset = 0;
      }
      final n = min(count - written, _pending.length - _offset);
      result.setRange(written, written + n, _pending, _offset);
      written += n;
      _offset += n;
    }
    return result;
  }

  Stream<List<int>> body(int size) async* {
    var left = size;
    while (left > 0) {
      final part = await exact(min(left, _chunk));
      left -= part.length;
      yield part;
    }
  }
}

/// A fresh server challenge is echoed within pinned mutual TLS. Each item ID
/// is consumed before approval, including denied and interrupted attempts.
class CompanionReplayGuard {
  CompanionReplayGuard({
    MonotonicClock? clock,
    this.lifetime = companionItemLifetime,
  }) : _clock = clock ?? _processElapsed;

  final MonotonicClock _clock;
  final Duration lifetime;
  final Set<String> _used = {};
  final Map<String, int> _sessionCount = {};
  final Map<String, Duration> _firstSeen = {};

  void consume(CompanionItem item) {
    item.validate();
    final now = _clock();
    final first = _firstSeen.putIfAbsent(item.sessionId, () => now);
    final elapsed = now - first;
    if (elapsed > lifetime) {
      debugPrint(
        '[ELIO_NET] companion item rejected: session older than '
        '${lifetime.inSeconds}s on the monotonic clock '
        '(elapsed ${elapsed.inSeconds}s)',
      );
      throw const FormatException('Invalid or expired companion item');
    }
    final key = '${item.sessionId}:${item.itemId}';
    if (_used.length >= 10000 ||
        (_sessionCount[item.sessionId] ?? 0) >= 100 ||
        !_used.add(key)) {
      throw const FormatException('Companion item replayed');
    }
    _sessionCount[item.sessionId] = (_sessionCount[item.sessionId] ?? 0) + 1;
  }
}

class AndroidCompanionTransfer {
  /// Connects and completes mutual TLS. Both steps stop at once when
  /// [cancellation] fires, so Cancel works while still waiting for the PC.
  static Future<SecureSocket> _openSecure({
    required String host,
    required int port,
    required TransferIdentity identity,
    required String tlsServerName,
    CompanionCancellation? cancellation,
    Duration connectTimeout = _connectTimeout,
    Duration handshakeTimeout = _handshakeTimeout,
  }) async {
    final task = await Socket.startConnect(host, port);
    cancellation?.attachConnecting(task);
    final Socket raw;
    try {
      raw = await task.socket.timeout(
        connectTimeout,
        onTimeout: () {
          task.cancel();
          throw TimeoutException('Connecting timed out', connectTimeout);
        },
      );
    } catch (_) {
      if (cancellation?.cancelled ?? false) throw TransferCancelled();
      rethrow;
    }
    try {
      cancellation?.attachRaw(raw);
      // Destroying the raw socket does not always fail a handshake in flight,
      // so Cancel is raced against it explicitly.
      return await Future.any<SecureSocket>([
        SecureSocket.secure(
          raw,
          host: tlsServerName,
          context: identity.context,
        ).timeout(handshakeTimeout),
        if (cancellation != null)
          cancellation._signal.future.then<SecureSocket>(
            (_) => throw TransferCancelled(),
          ),
      ]);
    } catch (_) {
      raw.destroy();
      if (cancellation?.cancelled ?? false) throw TransferCancelled();
      rethrow;
    }
  }

  /// Quick check, before any original is staged, that Elio's receiver answers
  /// at this address. Completes the same TLS handshake a transfer would and
  /// reads the receiver's challenge, then hangs up without sending anything.
  /// Throws [ReceiverUnavailable] when nothing answers within [timeout].
  static Future<void> probe({
    required String host,
    required int port,
    required TransferIdentity identity,
    required String tlsServerName,
    CompanionCancellation? cancellation,
    Duration timeout = _probeTimeout,
  }) async {
    SecureSocket? socket;
    try {
      try {
        socket = await _openSecure(
          host: host,
          port: port,
          identity: identity,
          tlsServerName: tlsServerName,
          cancellation: cancellation,
          connectTimeout: timeout,
          handshakeTimeout: timeout,
        );
      } on TransferCancelled {
        rethrow;
      } on HandshakeException {
        rethrow; // Pairing/certificate problem, not "not running".
      } catch (error) {
        throw ReceiverUnavailable(error);
      }
      cancellation?.attach(socket);
      identity.verify(socket);
      try {
        await _Reader(socket).exact(32, timeout: timeout);
      } catch (error) {
        if (cancellation?.cancelled ?? false) throw TransferCancelled();
        throw ReceiverUnavailable(error);
      }
    } finally {
      cancellation?.detach();
      socket?.destroy();
    }
  }

  static Future<SecureServerSocket> bind({
    required InternetAddress address,
    required int port,
    required TransferIdentity identity,
  }) => NetworkTransfer.bind(address: address, port: port, identity: identity);

  /// Cleans up any orphaned .elio-companion-* temporary directories left
  /// behind by interrupted or crashed transfers.
  static void cleanStaleCompanionStaging(Directory destination) {
    try {
      if (!destination.existsSync()) return;
      for (final entity in destination.listSync(followLinks: false)) {
        if (entity is Directory) {
          final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
          if (name != null && name.startsWith('.elio-companion-')) {
            try {
              entity.deleteSync(recursive: true);
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  static Future<CompanionReceipt> receive({
    required SecureSocket socket,
    required TransferIdentity identity,
    required Directory destination,
    required int maxBytes,
    required CompanionReplayGuard replayGuard,
    required Future<bool> Function(CompanionItem) approve,
    CompanionCancellation? cancellation,
    void Function(int, int)? onProgress,
    CompanionBatchApproval? batchApproval,
    Future<bool> Function(CompanionBatchManifest)? approveBatch,
    void Function(CompanionBatchApproval)? onBatchApproved,
    void Function(CompanionItem)? onItemStart,
    bool strictPerFileApproval = false,
  }) async {
    Directory? partialDirectory;
    try {
      cancellation?.attach(socket);
      identity.verify(socket);
      if (maxBytes < 0 || !await destination.exists()) {
        throw const FileSystemException('Approved destination unavailable');
      }
      cleanStaleCompanionStaging(destination);
      final reader = _Reader(socket);
      final random = Random.secure();
      final challenge = List<int>.generate(32, (_) => random.nextInt(256));
      socket.add(challenge);
      await socket.flush().timeout(_timeout);
      final Uint8List lengthBytes;
      try {
        lengthBytes = await reader.exact(4);
      } on FormatException catch (e) {
        // EOF before the first header byte: nothing was requested.
        if (e.message == 'Device disconnected') {
          throw const CompanionConnectionClosedEarly();
        }
        rethrow;
      } on SocketException {
        // Reset instead of a clean close, same meaning.
        throw const CompanionConnectionClosedEarly();
      } on TlsException {
        throw const CompanionConnectionClosedEarly();
      }
      final length = ByteData.sublistView(lengthBytes).getUint32(0);
      if (length == 0 || length > _maxHeader) {
        throw const FormatException('Invalid header length');
      }
      final header = jsonDecode(utf8.decode(await reader.exact(length)));
      if (header is! Map<String, dynamic> ||
          header['challenge'] != base64.encode(challenge)) {
        throw const FormatException('Stale companion challenge');
      }
      final senderDeviceName = header['deviceName'] as String?;
      final item = CompanionItem.fromJson(header);
      const zeroHash =
          '0000000000000000000000000000000000000000000000000000000000000000';
      if (item.sha256.isEmpty || item.sha256 == zeroHash) {
        throw const FormatException(
          'Item must provide a valid non-zero SHA-256 for transfer',
        );
      }
      if (item.size > maxBytes) {
        throw const FormatException('Media exceeds limit');
      }
      replayGuard.consume(item);

      final bool accepted;
      if (!strictPerFileApproval && batchApproval != null) {
        batchApproval.verifyNextItem(
          item,
          actualPeerSha256: identity.peerSha256,
          actualDestination: destination.path,
        );
        accepted = true;
      } else if (!strictPerFileApproval &&
          header['batchManifest'] != null &&
          approveBatch != null) {
        final manifestRaw = header['batchManifest'] as Map<String, dynamic>;
        final manifest = CompanionBatchManifest.fromJson(manifestRaw);
        if (manifest.sessionId != item.sessionId ||
            manifest.items.isEmpty ||
            manifest.items.first.itemId != item.itemId ||
            manifest.items.first.uri != item.uri ||
            manifest.items.first.size != item.size) {
          throw const FormatException(
            'Batch manifest does not match initial item',
          );
        }
        final userApproved = await approveBatch(manifest).timeout(
          const Duration(minutes: 5),
        );
        if (userApproved) {
          final newApproval = CompanionBatchApproval(
            manifest: manifest,
            destinationPath: destination.path,
            approvedAt: DateTime.now().millisecondsSinceEpoch,
            peerSha256: identity.peerSha256,
          );
          newApproval.verifyNextItem(
            item,
            actualPeerSha256: identity.peerSha256,
            actualDestination: destination.path,
          );
          onBatchApproved?.call(newApproval);
          accepted = true;
        } else {
          accepted = false;
        }
      } else {
        accepted = await approve(item).timeout(const Duration(minutes: 2));
      }

      socket.add([accepted ? 2 : 0]);
      await socket.flush().timeout(_timeout);
      if (!accepted) throw TransferRejected();
      onItemStart?.call(item);
      partialDirectory = await destination.createTemp('.elio-companion-');
      final staged = await receiveFile(
        directory: partialDirectory,
        metadata: TransferFile(
          name: item.name,
          size: item.size,
          sha256: item.sha256,
        ),
        bytes: reader.body(item.size),
        isCancelled: () => cancellation?.cancelled ?? false,
        onProgress: onProgress,
      );
      if (await staged.length() != item.size ||
          await sha256File(staged) != item.sha256) {
        throw const FormatException('Saved copy verification failed');
      }
      // A unique prefix avoids replacing any existing destination file.
      final safeName = TransferFile(
        name: item.name,
        size: item.size,
        sha256: item.sha256,
      ).name;
      final outputName = utf8.encode(safeName).length <= 240
          ? safeName
          : 'selected-original';
      File target;
      var collisionRetries = 0;
      while (true) {
        final prefix = newCompanionId().substring(0, 12);
        target = File(
          '${destination.path}${Platform.pathSeparator}$prefix-$outputName',
        );
        if (!await target.exists()) break;
        if (++collisionRetries > 20) {
          throw const FileSystemException('Destination collision');
        }
      }
      File published;
      try {
        published = await staged.rename(target.path);
      } on FileSystemException {
        published = await staged.copy(target.path);
        await staged.delete();
      }
      if (await published.length() != item.size ||
          await sha256File(published) != item.sha256) {
        if (await published.exists()) await published.delete();
        throw const FormatException('Destination file verification failed');
      }

      VerifiedCopyReceipt? signedMoveReceipt;
      final isMoveRequested =
          header['isMove'] == true || header['operationType'] == 'move';
      if (isMoveRequested && identity.privateKeyPem != null) {
        final moveOpId = header['moveOpId'] as String? ?? newCompanionId();
        final verifiedBytes = await published.length();
        final verifiedHash = await sha256File(published);

        signedMoveReceipt = VerifiedCopyReceipt.createSigned(
          receiptId: 'receipt-${newCompanionId()}',
          transferId: item.sessionId,
          moveOpId: moveOpId,
          peerFingerprint: identity.peerSha256,
          receiverFingerprint: identity.ownFingerprint ?? '',
          receiverPrivateKey: identity.privateKeyPem!,
          senderDeviceName: senderDeviceName ?? 'Android Device',
          sourceUri: item.uri,
          sourceMediaId: item.mediaId,
          sourceVolume: item.volume,
          sourceGeneration: item.generation,
          sourceName: item.name,
          sourceSize: item.size,
          destinationPath: published.path,
          verifiedBytes: verifiedBytes,
          destinationSha256: verifiedHash,
          verifiedAt: DateTime.now().millisecondsSinceEpoch,
          operationType: MoveOperationType.move,
          expiresAt: DateTime.now().millisecondsSinceEpoch + 3600000,
        );
      }

      socket.add([1]);
      if (isMoveRequested && signedMoveReceipt != null) {
        final receiptJson = jsonEncode(signedMoveReceipt.toJson());
        final receiptBytes = utf8.encode(receiptJson);
        socket.add(
          (ByteData(4)..setUint32(0, receiptBytes.length)).buffer.asUint8List(),
        );
        socket.add(receiptBytes);
      }
      await socket.flush().timeout(_timeout);
      return CompanionReceipt(
        item,
        published,
        senderDeviceName: senderDeviceName,
        moveReceipt: signedMoveReceipt,
      );
    } finally {
      cancellation?.detach();
      socket.destroy();
      if (partialDirectory != null && await partialDirectory.exists()) {
        await partialDirectory.delete(recursive: true);
      }
    }
  }

  static Future<VerifiedCopyReceipt?> send({
    required String host,
    required int port,
    required TransferIdentity identity,
    required String tlsServerName,
    required CompanionItem item,
    required File stagedOriginal,
    String? localDeviceName,
    CompanionCancellation? cancellation,
    void Function(int, int)? onProgress,
    CompanionBatchManifest? batchManifest,
    bool isMove = false,
    String? moveOpId,
  }) async {
    item.validate();
    if (await stagedOriginal.length() != item.size ||
        await sha256File(stagedOriginal) != item.sha256) {
      throw const FormatException('Selected original changed before sending');
    }
    final socket = await _openSecure(
      host: host,
      port: port,
      identity: identity,
      tlsServerName: tlsServerName,
      cancellation: cancellation,
    );
    try {
      cancellation?.attach(socket);
      identity.verify(socket);
      final reader = _Reader(socket);
      final challenge = await reader.exact(
        32,
        timeout: _challengeTimeout,
        stage: 'challenge',
      );
      final headerMap = <String, dynamic>{
        ...item.toJson(),
        'challenge': base64.encode(challenge),
        if (localDeviceName != null && localDeviceName.isNotEmpty)
          'deviceName': localDeviceName,
        if (batchManifest != null)
          'batchManifest': batchManifest.toJson(),
        if (isMove) 'isMove': true,
        if (isMove) 'operationType': 'move',
        'moveOpId': ?moveOpId,
      };
      final header = utf8.encode(jsonEncode(headerMap));
      if (header.length > _maxHeader) {
        throw const FormatException('Header too large');
      }
      socket.add(
        (ByteData(4)..setUint32(0, header.length)).buffer.asUint8List(),
      );
      socket.add(header);
      await socket.flush().timeout(_timeout);
      final response = (await reader.exact(1, stage: 'approval'))[0];
      if (response == 0) throw TransferRejected();
      if (response != 2) throw const FormatException('Invalid approval');
      var sent = 0;
      await for (final data in stagedOriginal.openRead()) {
        if (cancellation?.cancelled ?? false) throw TransferCancelled();
        socket.add(data);
        await socket.flush().timeout(_timeout);
        sent += data.length;
        onProgress?.call(sent, item.size);
      }
      if (sent != item.size ||
          (await reader.exact(1, stage: 'verification'))[0] != 1) {
        throw const FormatException('Copy not verified by receiver');
      }

      VerifiedCopyReceipt? moveReceipt;
      if (isMove) {
        final lengthBytes = await reader.exact(4, stage: 'receipt');
        final receiptLen = ByteData.sublistView(lengthBytes).getUint32(0);
        if (receiptLen == 0 || receiptLen > 64 * 1024) {
          throw const FormatException('Invalid Move receipt payload length');
        }
        final receiptBytes = await reader.exact(
          receiptLen,
          stage: 'receipt',
        );
        final receiptMap =
            jsonDecode(utf8.decode(receiptBytes)) as Map<String, dynamic>;
        moveReceipt = VerifiedCopyReceipt.fromJson(receiptMap)..markReceived();
      }
      return moveReceipt;
    } finally {
      cancellation?.detach();
      socket.destroy();
    }
  }
}
