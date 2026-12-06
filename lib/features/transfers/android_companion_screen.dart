import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/move/android_move_foundation.dart';
import '../../core/move/move_receipt.dart';
import '../../core/move/move_receipt_store.dart';
import '../../core/move/move_state.dart';
import '../../core/security/device_identity.dart';
import '../../core/security/device_name.dart';
import '../../core/security/trusted_devices.dart';
import '../../core/transfers/android_companion_transfer.dart';
import '../../core/transfers/companion_batch_manifest.dart';
import '../../core/transfers/companion_receiver.dart';
import '../../core/transfers/companion_transfer_log.dart';
import '../../core/transfers/companion_transfer_tracker.dart';
import '../../core/transfers/network_addresses.dart';
import '../../core/transfers/network_transfer.dart';
import '../../core/transfers/receive_file.dart';
import '../../core/transfers/transfer_formatting.dart';
import '../../l10n/app_localizations.dart';
import 'android_media_picker.dart';
import 'companion_batch_dialog.dart';
import 'companion_log_screen.dart';
import 'companion_progress_card.dart';
import 'companion_transfer_history_screen.dart';
import 'companion_widgets.dart';
import 'pairing_screen.dart';

class _UiMessage {
  const _UiMessage(this.template, [this.args = const {}]);
  final String template;
  final Map<String, String> args;
  String render(BuildContext context) => context.trf(template, args);
}

/// Message shown when a Move receipt is rejected. `{name}` is the file.
@visibleForTesting
String moveRejectionTemplate(MoveReceiptRejection rejection) =>
    switch (rejection) {
      MoveReceiptRejection.unsigned =>
        'Move blocked: the computer sent no signature for "{name}". All originals are kept on the phone.',
      MoveReceiptRejection.badSignature =>
        'Move blocked: the signature for "{name}" is not valid. Pair the devices again. All originals are kept on the phone.',
      MoveReceiptRejection.mismatch =>
        'Move blocked: the receipt from the computer does not match the sent file "{name}". All originals are kept on the phone.',
      MoveReceiptRejection.invalid =>
        'Move blocked: the receipt for "{name}" is expired or invalid. All originals are kept on the phone.',
    };

/// Message shown when the computer's re-check stops a Move.
@visibleForTesting
String moveCheckTemplate(String status) => switch (status) {
  'missing' =>
    'Move stopped: "{name}" is no longer on the computer. All originals are kept on the phone.',
  'changed' =>
    'Move stopped: "{name}" was changed on the computer after copying. All originals are kept on the phone.',
  'unavailable' =>
    'Move stopped: the computer cannot open "{name}" (another program may be using it). All originals are kept on the phone.',
  'unknown' =>
    'Move stopped: the computer no longer knows the copy of "{name}" (receiving was restarted). Copy again; all originals are kept on the phone.',
  _ =>
    'Move stopped: the computer could not re-check "{name}" (not reachable, or Elio on the computer is outdated). All originals are kept on the phone.',
};

class AndroidCompanionScreen extends StatefulWidget {
  const AndroidCompanionScreen({
    super.key,
    this.initialAddresses,
    this.initialDestination,
    this.debugBinder,
    this.debugIdentity,
    this.initialPeers,
    this.debugPhoneSelection,
  });

  /// Test seams. Production screens discover the real interfaces, use the
  /// folder picker and load the certificate and peers from secure storage.
  final List<NetworkAddressOption>? initialAddresses;
  final Directory? initialDestination;
  final CompanionBinder? debugBinder;
  final DeviceIdentity? debugIdentity;
  final List<TrustedDevice>? initialPeers;

  /// Test seam: shows the phone layout with these originals already selected.
  final List<Map<String, dynamic>>? debugPhoneSelection;

  @override
  State<AndroidCompanionScreen> createState() => _AndroidCompanionScreenState();
}

class _AndroidCompanionScreenState extends State<AndroidCompanionScreen> {
  static const channel = MethodChannel('elio/android_companion');

  final _trust = TrustedDeviceStore();
  final host = TextEditingController();
  final port = TextEditingController(text: '49329');
  List<TrustedDevice> peers = [];
  TrustedDevice? peer;
  List<Map<String, dynamic>> picked = [];
  final List<_UiMessage> itemResults = [];
  final replay = CompanionReplayGuard();
  late final CompanionReceiverController receiver;

  List<NetworkAddressOption> addresses = [];
  NetworkAddressOption? address;
  String? addressError;
  String? identityError;
  String? fingerprint;
  Directory? destination;

  _UiMessage? pairingNote;
  _UiMessage? receiverNote;
  _UiMessage? phoneStatus;
  String? peersError;
  String? portError;
  bool selecting = false;
  bool sending = false;
  CompanionCancellation? active;
  CompanionTransferTracker? tracker;
  CompanionTransferLogSession? currentLogSession;
  bool strictPerFileApproval = false;

  @override
  void initState() {
    super.initState();
    picked = [...?widget.debugPhoneSelection];
    destination = widget.initialDestination;
    port.addListener(_validatePort);
    receiver = CompanionReceiverController(
      identityProvider: _receiverIdentity,
      approve: approve,
      replayGuard: replay,
      bind: widget.debugBinder ?? AndroidCompanionTransfer.bind,
      onReceipt: _onReceipt,
      onTransferError: _onTransferError,
      onProgress: (received, total) {
        tracker?.updateFileProgress(received);
      },
      onItemStart: _onItemStart,
      approveBatch: approveBatch,
      strictPerFileApproval: strictPerFileApproval,
    )..addListener(_receiverChanged);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    if (Platform.isAndroid) unawaited(_reconcileInterruptedMove());
    await Future.wait([_loadCertificate(), refreshAddresses(), loadPeers()]);
  }

  MoveReceiptStore? _journal;

  /// The Move journal lives in app-private storage and survives restarts.
  Future<MoveReceiptStore> _moveJournal() async => _journal ??= MoveReceiptStore(
    storageFile: MoveReceiptStore.fileIn(await getApplicationSupportDirectory()),
  );

  /// After a crash or restart in the middle of a Move, asks MediaStore where
  /// each original is and tells the user. Never deletes or re-requests.
  Future<void> _reconcileInterruptedMove() async {
    _UiMessage? note;
    try {
      final store = await _moveJournal();
      await store.init();
      final summary = await AndroidMoveCoordinator(
        backend: AndroidMediaStoreNativeBackend(),
        receiptStore: store,
      ).reconcileAll(isDryRun: false);
      if (store.corruptJournalBackup != null) {
        note = _UiMessage(
          'The Move journal was unreadable and was kept as {path}. Check the gallery and the Android Trash.',
          {'path': store.corruptJournalBackup!.path},
        );
      } else if (!summary.isEmpty) {
        note = _UiMessage(
          'An interrupted Move was checked: {trashed} in the Android Trash, {retained} still on the phone, {uncertain} unclear. Nothing was deleted automatically.',
          {
            'trashed': '${summary.trashed.length}',
            'retained': '${summary.retained.length}',
            'uncertain': '${summary.uncertain.length}',
          },
        );
      }
    } catch (error) {
      debugPrint('[ELIO_MOVE] Reconciliation failed: $error');
      note = _UiMessage(
        'Could not check an interrupted Move: {error}',
        {'error': '$error'},
      );
    }
    if (note != null && mounted) setState(() => phoneStatus = note);
  }

  Future<void> _loadCertificate() async {
    try {
      final own =
          widget.debugIdentity ?? await DeviceIdentityStore().loadOrCreate();
      if (mounted) setState(() => fingerprint = own.fingerprint);
    } catch (error) {
      if (mounted) {
        setState(
          () => identityError = context.trf(
            'Certificate could not be loaded: {error}',
            {'error': '$error'},
          ),
        );
      }
    }
  }

  Future<TransferIdentity> _receiverIdentity() async {
    final selected = peer;
    if (selected == null) throw StateError('Pair with the phone first.');
    final own =
        widget.debugIdentity ?? await DeviceIdentityStore().loadOrCreate();
    return TransferIdentity(
      certificate: own.certificate.codeUnits,
      privateKey: own.privateKey.codeUnits,
      trustedCa: selected.certificate.codeUnits,
      peerSha256: selected.fingerprint,
      privateKeyPem: own.privateKey,
      certificatePem: own.certificate,
      ownFingerprint: own.fingerprint,
    );
  }

  Future<TransferIdentity> identity() async {
    final selected = peer;
    if (selected == null) throw StateError('Pair with the phone first.');
    final own =
        widget.debugIdentity ?? await DeviceIdentityStore().loadOrCreate();
    return TransferIdentity(
      certificate: own.certificate.codeUnits,
      privateKey: own.privateKey.codeUnits,
      trustedCa: selected.certificate.codeUnits,
      peerSha256: selected.fingerprint,
      privateKeyPem: own.privateKey,
      certificatePem: own.certificate,
      ownFingerprint: own.fingerprint,
    );
  }

  void _receiverChanged() {
    if (mounted) setState(() {});
  }

  Future<void> refreshAddresses() async {
    try {
      final found = widget.initialAddresses ?? await discoverNetworkAddresses();
      if (!mounted) return;
      setState(() {
        addresses = List.of(found);
        final previous = address?.key;
        address =
            found.where((entry) => entry.key == previous).firstOrNull ??
            found.firstOrNull;
        addressError = found.isEmpty
            ? context.tr(
                'No local IPv4 address was found. Connect to the local network and refresh.',
              )
            : null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => addressError = context.trf(
            'The selected address {address} is not available. Choose another network address.',
            {'address': address?.address ?? '—'},
          ),
        );
      }
    }
  }

  void _syncPeerEndpoint(TrustedDevice targetPeer) {
    if (targetPeer.lastHost != null && targetPeer.lastHost!.isNotEmpty) {
      host.text = targetPeer.lastHost!;
    }
    if (targetPeer.lastPort != null) {
      port.text = '${targetPeer.lastPort}';
    }
  }

  Future<void> _renamePeer() async {
    final current = peer;
    if (current == null) return;
    final controller = TextEditingController(text: current.customName ?? '');
    final hint = current.deviceName ?? current.displayNameOrFallback;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Rename device')),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: context.tr('Device name'),
            hintText: hint,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('Save')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      final newName = controller.text.trim();
      await _trust.updateCustomName(
        current.dnsName,
        newName.isEmpty ? null : newName,
      );
      await loadPeers(selectedDnsName: current.dnsName);
    }
  }

  Future<void> loadPeers({String? selectedDnsName}) async {
    try {
      final value = widget.initialPeers ?? await _trust.list();
      if (!mounted) return;
      setState(() {
        peers = value;
        if (selectedDnsName != null) {
          peer = value
              .where((entry) => entry.dnsName == selectedDnsName)
              .firstOrNull;
        }
        peer ??= value
            .where((entry) => entry.dnsName == peer?.dnsName)
            .firstOrNull;
        peer ??= value.firstOrNull;
        peersError = null;
        if (peer != null) {
          _syncPeerEndpoint(peer!);
        }
      });
    } catch (error) {
      if (mounted) setState(() => peersError = '$error');
    }
  }

  void _validatePort() {
    final value = int.tryParse(port.text);
    final error = value == null || value < 1 || value > 65535
        ? context.tr('Invalid port')
        : null;
    if (error != portError) setState(() => portError = error);
  }

  int get portNumber {
    final value = int.tryParse(port.text);
    if (value == null || value < 1 || value > 65535) {
      throw const FormatException('Invalid port');
    }
    return value;
  }

  @override
  void dispose() {
    active?.cancel();
    receiver.removeListener(_receiverChanged);
    receiver.dispose();
    port.removeListener(_validatePort);
    if (Platform.isAndroid) unawaited(channel.invokeMethod<void>('clear'));
    host.dispose();
    port.dispose();
    super.dispose();
  }

  void record(_UiMessage message) {
    if (!mounted) return;
    setState(() {
      itemResults.add(message);
      if (itemResults.length > 100) itemResults.removeAt(0);
    });
  }

  _UiMessage _errorMessage(Object error) {
    if (error is ReceiverUnavailable) {
      return const _UiMessage(
        'The receiver is not running. On the computer open Elio and start receiving, check that both devices are on the same Wi-Fi and that the firewall allows Elio, then try again. Nothing was copied; the originals were not touched.',
      );
    }
    if (error is CompanionPeerClosed) {
      return _UiMessage(switch (error.stage) {
        'challenge' =>
          'The computer closed the connection before the transfer started (it was busy or restarted receiving). Nothing was copied; the originals were not touched. Try again.',
        'approval' =>
          'The computer closed the connection before approving the file. Nothing was copied; the originals were not touched. Try again.',
        'verification' =>
          'The computer closed the connection before confirming the copy, so it is not verified. The original was not touched and Move did not run. Try again.',
        _ =>
          'The computer closed the connection before sending the Move receipt, so the copy is not verified. The original was not touched and Move did not run. Try again.',
      });
    }
    if (error is TransferRejected) {
      return const _UiMessage('Transfer declined; original retained.');
    }
    if (error is TransferCancelled) {
      return const _UiMessage('Transfer cancelled; original retained.');
    }
    if (error is HandshakeException) {
      return const _UiMessage(
        'Secure connection check failed. Pair both devices again and retry; the original is retained.',
      );
    }
    if (error is SocketException) {
      return const _UiMessage(
        'Could not reach the other device. Check the IP address, port, Wi-Fi network and firewall; the original is retained.',
      );
    }
    if (error is TimeoutException) {
      return const _UiMessage(
        'The connection timed out. Check the network and retry; the original is retained.',
      );
    }
    if (error is PlatformException) {
      if (error.code == 'PERMISSION_DENIED') {
        return _UiMessage(
          'Media permission denied on phone: {error}. No media was changed.',
          {'error': error.message ?? error.code},
        );
      }
      if (error.code == 'MEDIA_NOT_FOUND') {
        return _UiMessage(
          'Original media not found on phone: {error}. No media was changed.',
          {'error': error.message ?? error.code},
        );
      }
      if (error.code == 'INVALID_URI') {
        return _UiMessage(
          'Invalid media URI on phone: {error}. No media was changed.',
          {'error': error.message ?? error.code},
        );
      }
      if (error.code == 'PROVIDER_ERROR') {
        return _UiMessage(
          'Android media provider error: {error}. No media was changed.',
          {'error': error.message ?? error.code},
        );
      }
      if (error.code == 'SESSION_EXPIRED') {
        return const _UiMessage(
          'Session expired. Select the items again and retry; the original is retained.',
        );
      }
      if (error.code == 'SESSION_INVALID') {
        return _UiMessage(
          'Selected item changed or is invalid: {error}. Select it again; original retained.',
          {'error': error.message ?? error.code},
        );
      }
      return _UiMessage('Phone action failed: {error}. No media was changed.', {
        'error': error.message ?? error.code,
      });
    }
    if (error is FormatException) {
      final detail = (error.message).toLowerCase();
      if (detail.contains('expired')) {
        return const _UiMessage(
          'Session expired. Select the items again and retry; the original is retained.',
        );
      }
      if (detail.contains('replay') || detail.contains('already used')) {
        return const _UiMessage(
          'This selection was already used. Select the item again; the original is retained.',
        );
      }
      if (detail.contains('identity') || detail.contains('changed')) {
        return const _UiMessage(
          'The selected item changed on the phone. Select it again; the original is retained.',
        );
      }
    }
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      final detail = error.toString().toLowerCase();
      if (code == 112 ||
          code == 28 ||
          detail.contains('disk full') ||
          detail.contains('space')) {
        return const _UiMessage(
          'Insufficient disk space on destination. Free up disk space and try again.',
        );
      }
      return _UiMessage(
        'File system error on destination: {error}',
        {'error': error.message},
      );
    }
    return _UiMessage('Transfer unverified: {error}', {'error': '$error'});
  }

  _UiMessage _listenerFailure(Object? error, String bindAddress, int bindPort) {
    final code = error is SocketException ? error.osError?.errorCode : null;
    final detail = '$error'.toLowerCase();
    final bindConflict =
        code == 10048 ||
        code == 10013 ||
        detail.contains('bind') ||
        detail.contains('already in use');
    if (bindConflict) {
      return _UiMessage(
        'Port {port} is already in use. Stop the other program or choose another port.',
        {'port': '$bindPort'},
      );
    }
    if (code == 10049) {
      return _UiMessage(
        'The selected address {address} is not available. Choose another network address.',
        {'address': bindAddress},
      );
    }
    if (error is SocketException) {
      return _UiMessage(
        'Could not start the listener on {address}:{port}. Check the address, port and firewall, then try again.',
        {'address': bindAddress, 'port': '$bindPort'},
      );
    }
    return _UiMessage(
      'Could not start the listener on {address}:{port}: {error}',
      {'address': bindAddress, 'port': '$bindPort', 'error': '$error'},
    );
  }

  void _onItemStart(CompanionItem item) {
    if (mounted) {
      setState(() {
        tracker?.startFile(item.name, item.size);
        tracker?.setState(CompanionTransferState.transferring);
      });
    }
  }

  void _onReceipt(CompanionReceipt receipt) {
    tracker?.finishFile(receipt.item.size);
    final isBatchDone = receiver.currentBatchApproval == null ||
        receiver.currentBatchApproval!.remainingCount == 0;
    if (isBatchDone) {
      tracker?.setState(CompanionTransferState.completed);
      currentLogSession?.markCompleted();
    }
    final message = _UiMessage(
      'Verified copy saved: {path}. File SHA-256: {hash}. Phone original retained.',
      {'path': receipt.file.path, 'hash': receipt.item.sha256},
    );
    record(message);
    currentLogSession?.add(CompanionLogEntry(
      name: receipt.item.name,
      size: receipt.item.size,
      status: CompanionLogStatus.success,
      timestamp: DateTime.now(),
      sha256: receipt.item.sha256,
      savedPath: receipt.file.path,
    ));
    if (receipt.senderDeviceName != null &&
        receipt.senderDeviceName!.isNotEmpty &&
        peer != null &&
        peer!.deviceName != receipt.senderDeviceName) {
      unawaited(
        _trust
            .updateDeviceName(peer!.dnsName, receipt.senderDeviceName!)
            .then((_) {
              if (mounted) loadPeers(selectedDnsName: peer!.dnsName);
            }),
      );
    }
    if (mounted) setState(() => receiverNote = message);
  }

  void _onTransferError(Object error) {
    debugPrint('[ELIO_NET] receiver transfer error: $error');
    final message = _errorMessage(error);
    final errorStr = mounted ? message.render(context) : '$error';
    tracker?.setState(
      CompanionTransferState.failed,
      error: errorStr,
    );
    currentLogSession?.add(CompanionLogEntry(
      name: tracker?.currentFileName ?? 'item',
      size: tracker?.currentFileTotal ?? 0,
      status: error is TransferCancelled
          ? CompanionLogStatus.cancelled
          : CompanionLogStatus.failed,
      timestamp: DateTime.now(),
      error: errorStr,
    ));
    currentLogSession?.markCompleted();
    record(message);
    if (mounted) setState(() => receiverNote = message);
  }

  Future<bool> approve(CompanionItem item) async {
    if (!strictPerFileApproval && receiver.currentBatchApproval != null) {
      return true;
    }
    final targetDest = receiver.destinationPath ??
        destination?.path ??
        context.tr('No destination folder selected.');
    final peerName = peer?.deviceName ?? peer?.dnsName ?? context.tr('Android phone');

    final accepted = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: Text(context.tr('Accept selected Android original?')),
            content: SelectableText(
              context.trf(
                '{name}\n{size} bytes\n{uri}\n\nSave in {destination}?',
                {
                  'name': item.name,
                  'size': '${item.size}',
                  'uri': item.uri,
                  'destination': targetDest,
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.tr('Decline')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.tr('Accept copy')),
              ),
            ],
          ),
        ) ??
        false;

    if (accepted && (currentLogSession == null || currentLogSession!.isCompleted)) {
      final session = CompanionTransferLogStore.instance.startSession(
        sessionId: item.sessionId,
        peerDeviceName: peerName,
        isReceiver: true,
        totalPlannedFiles: 1,
        totalPlannedBytes: item.size,
      );
      currentLogSession = session;
      final newTracker = CompanionTransferTracker(
        totalFiles: 1,
        totalBytes: item.size,
      );
      newTracker.start();
      newTracker.startFile(item.name, item.size);
      if (mounted) setState(() => tracker = newTracker);
    }
    return accepted;
  }

  Future<bool> approveBatch(CompanionBatchManifest manifest) async {
    final targetDest = receiver.destinationPath ??
        destination?.path ??
        context.tr('No destination folder selected.');
    final peerName = manifest.senderDeviceName ??
        peer?.deviceName ??
        peer?.dnsName ??
        context.tr('Android phone');

    final accepted = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => CompanionBatchApprovalDialog(
            manifest: manifest,
            destinationPath: targetDest,
            peerDeviceName: peerName,
          ),
        ) ??
        false;

    if (accepted) {
      final session = CompanionTransferLogStore.instance.startSession(
        sessionId: manifest.sessionId,
        peerDeviceName: peerName,
        isReceiver: true,
        totalPlannedFiles: manifest.totalFiles,
        totalPlannedBytes: manifest.totalBytes,
      );
      currentLogSession = session;
      final newTracker = CompanionTransferTracker(
        totalFiles: manifest.totalFiles,
        totalBytes: manifest.totalBytes,
      );
      newTracker.start();
      if (mounted) setState(() => tracker = newTracker);
    }
    return accepted;
  }

  Future<void> pair() async {
    if (receiver.isActive) return;
    final result = await Navigator.of(context).push<TrustedDevice>(
      MaterialPageRoute<TrustedDevice>(
        builder: (_) => PairingScreen(
          port: 49328,
          autoStartListening: !Platform.isAndroid,
          bindAddress: address?.address,
        ),
      ),
    );
    await loadPeers(selectedDnsName: result?.dnsName);
    if (mounted) {
      if (result != null) {
        setState(
          () => pairingNote = const _UiMessage(
            'Pairing completed successfully. Device added.',
          ),
        );
      } else if (peers.isNotEmpty && peer != null) {
        setState(
          () => pairingNote = const _UiMessage(
            'Pairing completed successfully. Device added.',
          ),
        );
      }
    }
  }

  Future<void> chooseDestination() async {
    try {
      final path = await FilePicker.getDirectoryPath(
        dialogTitle: context.tr('Choose destination folder'),
      );
      if (path == null || !mounted) return;
      final target = Directory(path);
      if (!await target.exists()) {
        if (mounted) {
          setState(
            () =>
                receiverNote = const _UiMessage('Destination is unavailable.'),
          );
        }
        return;
      }
      if (mounted) {
        setState(() {
          destination = target;
          receiverNote = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => receiverNote = _UiMessage(
            'Could not start the receiver: {error}',
            {'error': '$error'},
          ),
        );
      }
    }
  }

  Future<void> startReceiving() async {
    if (peer == null) {
      setState(
        () => receiverNote = const _UiMessage('Pair with the phone first.'),
      );
      return;
    }
    final selectedAddress = address;
    if (selectedAddress == null) {
      setState(
        () => receiverNote = const _UiMessage(
          'No local IPv4 address was found. Connect to the local network and refresh.',
        ),
      );
      return;
    }
    final target = destination;
    if (target == null) {
      setState(
        () =>
            receiverNote = const _UiMessage('No destination folder selected.'),
      );
      return;
    }
    final int bindPort;
    try {
      bindPort = portNumber;
    } catch (_) {
      setState(() => portError = context.tr('Invalid port'));
      return;
    }
    setState(() => receiverNote = null);
    final started = await receiver.start(
      bindAddress: InternetAddress(selectedAddress.address),
      port: bindPort,
      destination: target,
    );
    if (!mounted) return;
    if (!started && receiver.phase == ListenerPhase.failed) {
      setState(
        () => receiverNote = _listenerFailure(
          receiver.error,
          selectedAddress.address,
          bindPort,
        ),
      );
    }
  }

  Future<void> stopReceiving() async {
    await receiver.stop();
    if (mounted) {
      setState(() => receiverNote = const _UiMessage('Receiver is stopped.'));
    }
  }

  Future<void> select() async {
    try {
      setState(() => selecting = true);
      final initialTokens = picked
          .map((e) => e['token'] as String? ?? '')
          .where((t) => t.isNotEmpty)
          .toList();

      final data = await Navigator.push<List<Map<String, dynamic>>>(
        context,
        MaterialPageRoute(
          builder: (context) => AndroidMediaGalleryPicker(
            channel: channel,
            initialSelectedTokens: initialTokens,
          ),
        ),
      );
      if (data == null) return;
      if (mounted) {
        setState(() {
          itemResults.clear();
          picked = data;
          phoneStatus = _UiMessage(
            'Selected {count} original(s). No media was changed.',
            {'count': '${picked.length}'},
          );
        });
      }
    } catch (error) {
      if (mounted) setState(() => phoneStatus = _errorMessage(error));
    } finally {
      if (mounted) setState(() => selecting = false);
    }
  }

  Future<void> send({
    bool isMove = false,
    List<VerifiedCopyReceipt>? collectedMoveReceipts,
    List<SentMoveItem>? collectedSentItems,
  }) async {
    var verified = 0;
    String? current;
    var currentIndex = -1;
    try {
      if (peer == null) {
        setState(
          () => phoneStatus = const _UiMessage('Pair with the phone first.'),
        );
        return;
      }
      if (picked.isEmpty) {
        setState(
          () => phoneStatus = const _UiMessage(
            'Select originals on this phone first',
          ),
        );
        return;
      }
      if (InternetAddress.tryParse(host.text.trim()) == null) {
        setState(
          () => phoneStatus = const _UiMessage('Enter receiver IP address'),
        );
        return;
      }
      final int targetPort;
      try {
        targetPort = portNumber;
      } catch (_) {
        setState(() => phoneStatus = const _UiMessage('Invalid port'));
        return;
      }
      final configured = await identity();
      final receiverPeer = peer!;
      final transfer = CompanionCancellation();
      active = transfer;

      final totalBatchBytes = picked.fold<int>(
        0,
        (sum, item) => sum + ((item['size'] as num?)?.toInt() ?? 0),
      );
      final newTracker = CompanionTransferTracker(
        totalFiles: picked.length,
        totalBytes: totalBatchBytes,
      );
      final logSession = CompanionTransferLogStore.instance.startSession(
        sessionId: picked.firstOrNull?['sessionId'] as String? ?? 'session',
        peerDeviceName: receiverPeer.deviceName ?? receiverPeer.displayNameOrFallback,
      );

      final localName = await DeviceNameService.getLocalDeviceName(
        channelOverride: channel,
      );

      CompanionBatchManifest? batchManifest;
      if (picked.length > 1) {
        const zeroHash =
            '0000000000000000000000000000000000000000000000000000000000000000';
        final manifestItems = <CompanionItem>[];
        for (var j = 0; j < picked.length; j++) {
          final p = picked[j];
          manifestItems.add(
            CompanionItem(
              sessionId: p['sessionId'] as String,
              itemId: p['token'] as String,
              uri: p['uri'] as String,
              volume: p['volume'] as String? ?? 'external',
              mediaId: (p['mediaId'] as num?)?.toInt() ?? 0,
              generation: (p['generation'] as num?)?.toInt() ?? 0,
              storeVersion: p['storeVersion'] as String? ?? 'v1',
              name: p['name'] as String? ?? 'original',
              mimeType: p['mimeType'] as String? ?? 'image/jpeg',
              size: (p['size'] as num?)?.toInt() ?? 0,
              sha256: zeroHash,
              expiresAt: (p['expiresAt'] as num?)?.toInt() ??
                  DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
              androidApi: (p['androidApi'] as num?)?.toInt() ?? 30,
            ),
          );
        }
        batchManifest = CompanionBatchManifest(
          batchId: newCompanionId(),
          sessionId: picked.first['sessionId'] as String,
          items: manifestItems,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          senderDeviceName: localName,
        );
      }

      setState(() {
        sending = true;
        tracker = newTracker;
        currentLogSession = logSession;
        phoneStatus = const _UiMessage('Reading selected originals…');
      });
      newTracker.start();

      // Before any original is read or staged: is anything listening?
      if (mounted) {
        setState(
          () => phoneStatus = const _UiMessage(
            'Checking that the receiver is running…',
          ),
        );
      }
      await AndroidCompanionTransfer.probe(
        host: host.text.trim(),
        port: targetPort,
        identity: configured,
        tlsServerName: receiverPeer.dnsName,
        cancellation: transfer,
      );
      if (transfer.cancelled) throw TransferCancelled();

      for (var i = 0; i < picked.length; i++) {
        currentIndex = i;
        final selection = picked[i];
        if (transfer.cancelled) throw TransferCancelled();
        final token = selection['token'] as String;
        final itemName = selection['name'] as String? ?? 'original';
        final itemSize = (selection['size'] as num?)?.toInt() ?? 0;
        current = '$itemName — ${selection['uri']}';
        newTracker.startFile(itemName, itemSize);
        final fileStopwatch = Stopwatch()..start();

        try {
          final staged = await channel.invokeMapMethod<String, dynamic>(
            'stage',
            {'token': token},
          );
          if (staged == null) throw StateError('Stage returned no item');
          final item = CompanionItem.fromJson({
            ...staged,
            'version': 3,
            'itemId': token,
          });
          if (item.sessionId != selection['sessionId'] ||
              item.uri != selection['uri'] ||
              item.mediaId != selection['mediaId'] ||
              item.generation != selection['generation']) {
            throw const FormatException('Selected URI identity changed');
          }
          if (mounted) {
            setState(
              () => phoneStatus = _UiMessage(
                'Sending {name} ({current}/{total})…',
                {
                  'name': item.name,
                  'current': '${verified + 1}',
                  'total': '${picked.length}',
                },
              ),
            );
          }
          final moveOpId = isMove ? newCompanionId() : null;
          final moveReceipt = await AndroidCompanionTransfer.send(
            host: host.text.trim(),
            port: targetPort,
            identity: configured,
            tlsServerName: receiverPeer.dnsName,
            item: item,
            stagedOriginal: File(staged['cachePath'] as String),
            localDeviceName: localName,
            cancellation: transfer,
            batchManifest: batchManifest,
            onProgress: (sent, _) {
              newTracker.updateFileProgress(sent);
            },
            isMove: isMove,
            moveOpId: moveOpId,
          );
          if (isMove && moveReceipt != null) {
            collectedMoveReceipts?.add(moveReceipt);
            collectedSentItems?.add(
              SentMoveItem(
                moveOpId: moveOpId!,
                sourceUri: item.uri,
                mediaId: item.mediaId,
                name: item.name,
                size: item.size,
                generation: item.generation,
                sha256: item.sha256,
              ),
            );
          }
          newTracker.markVerifying();
          verified++;
          fileStopwatch.stop();
          newTracker.finishFile(item.size);

          logSession.add(CompanionLogEntry(
            name: item.name,
            size: item.size,
            status: CompanionLogStatus.success,
            timestamp: DateTime.now(),
            sha256: item.sha256,
            elapsed: fileStopwatch.elapsed,
          ));

          final message = _UiMessage(
            'Verified copy: {name}. File SHA-256: {hash}. Phone original retained.',
            {
              'name': selection['name'] as String? ?? item.name,
              'hash': item.sha256,
            },
          );
          record(message);
          current = null;
          if (mounted) {
            setState(
              () => phoneStatus = isMove
                  ? _UiMessage(
                      '{verified}/{total} receiver-verified copies; awaiting Move authorization…',
                      {'verified': '$verified', 'total': '${picked.length}'},
                    )
                  : _UiMessage(
                      '{verified}/{total} receiver-verified copies; phone originals retained.',
                      {'verified': '$verified', 'total': '${picked.length}'},
                    ),
            );
          }
        } catch (itemErr) {
          debugPrint('[ELIO_NET] item "$itemName" failed: $itemErr');
          fileStopwatch.stop();
          final errStr = mounted
              ? _errorMessage(itemErr).render(context)
              : '$itemErr';
          logSession.add(CompanionLogEntry(
            name: itemName,
            size: itemSize,
            status: transfer.cancelled
                ? CompanionLogStatus.cancelled
                : CompanionLogStatus.failed,
            timestamp: DateTime.now(),
            error: errStr,
            elapsed: fileStopwatch.elapsed,
          ));
          rethrow;
        } finally {
          await channel.invokeMethod<void>('release', {'token': token});
        }
      }
      try {
        await _trust.updateEndpoint(
          receiverPeer.dnsName,
          host: host.text.trim(),
          port: targetPort,
        );
      } catch (_) {}
      newTracker.setState(CompanionTransferState.completed);
      if (mounted) {
        setState(
          () => phoneStatus = isMove
              ? const _UiMessage('Copy verified; awaiting Move authorization…')
              : const _UiMessage(
                  'All selected originals copied and receiver verified; phone originals retained.',
                ),
        );
      }
    } catch (error) {
      final failure = _errorMessage(error);
      final failureText = mounted ? failure.render(context) : '';
      tracker?.setState(
        active?.cancelled == true
            ? CompanionTransferState.cancelled
            : CompanionTransferState.failed,
        error: failureText,
      );
      if (current != null) {
        record(
          _UiMessage('Unverified: {name}. {error}', {
            'name': current,
            'error': failureText,
          }),
        );
      }
      if (currentIndex >= 0 && currentIndex < picked.length) {
        for (var rem = currentIndex + 1; rem < picked.length; rem++) {
          final unattempted = picked[rem];
          final name = unattempted['name'] as String? ?? 'original';
          final unattemptedSize = (unattempted['size'] as num?)?.toInt() ?? 0;
          currentLogSession?.add(CompanionLogEntry(
            name: name,
            size: unattemptedSize,
            status: CompanionLogStatus.unattempted,
            timestamp: DateTime.now(),
            error: failureText,
          ));
          record(
            _UiMessage(
              'Not attempted: {name}. Transfer stopped; original retained.',
              {'name': name},
            ),
          );
        }
      }
      if (mounted) {
        setState(
          () => phoneStatus = _UiMessage(
            '{verified}/{total} receiver-verified copies. Remaining items were not completed; phone originals retained. {error}',
            {
              'verified': '$verified',
              'total': '${picked.length}',
              'error': failureText,
            },
          ),
        );
      }
    } finally {
      active = null;
      if (mounted) setState(() => sending = false);
    }
  }

  bool _isTrackerActive(CompanionTransferTracker t) {
    return t.state == CompanionTransferState.preparing ||
        t.state == CompanionTransferState.awaitingApproval ||
        t.state == CompanionTransferState.transferring ||
        t.state == CompanionTransferState.verifying;
  }

  Future<void> _startMoveFlow() async {
    if (picked.isEmpty) return;
    if (picked.length > androidMoveMaxItems) {
      setState(() {
        phoneStatus = _UiMessage(
          'Move is limited to {max} files; {count} are selected. Nothing was copied or removed.',
          {'max': '$androidMoveMaxItems', 'count': '${picked.length}'},
        );
      });
      return;
    }
    final computer =
        peer?.deviceName ?? peer?.displayNameOrFallback ?? context.tr('the computer');
    final count = '${picked.length}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(FluentIcons.arrow_move_24_regular),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                ctx.trf('Move {count} originals to the computer?', {
                  'count': count,
                }),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              ctx.trf(
                'Elio copies {count} file(s) to {computer} and checks every copy (SHA-256).',
                {'count': count, 'computer': computer},
              ),
            ),
            const SizedBox(height: 8),
            Text(
              ctx.tr(
                'Right before Android asks you, the computer checks the copies again and locks them so they cannot change.',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              ctx.tr(
                'Android then shows its own dialog. If you allow it, the originals go to the Android Trash, where they can be restored for 30 days. Nothing is deleted permanently.',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              ctx.tr('If anything fails, all originals stay on the phone.'),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('confirm-move-btn'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.tr('Move')),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    await _executeMoveBatch();
  }

  Future<void> _executeMoveBatch() async {
    debugPrint('[ELIO_MOVE] Stage: MoveInitiated | Item count: ${picked.length}');

    final receiverPeer = peer;
    if (receiverPeer == null) {
      debugPrint('[ELIO_MOVE] No paired receiver peer selected');
      if (mounted) {
        setState(() {
          phoneStatus = const _UiMessage('Move failed: pair with desktop receiver first.');
        });
      }
      return;
    }

    // 1. Perform authenticated Copy to Windows, requesting signed Move receipts
    final receipts = <VerifiedCopyReceipt>[];
    final sentItems = <SentMoveItem>[];
    debugPrint('[ELIO_MOVE] Stage: AuthenticatedCopyStarting | Sending ${picked.length} item(s)');
    await send(
      isMove: true,
      collectedMoveReceipts: receipts,
      collectedSentItems: sentItems,
    );

    // 2. If copy succeeded and all receipts were received from Windows, proceed
    if (!mounted) return;
    if (tracker?.state != CompanionTransferState.completed) {
      debugPrint('[ELIO_MOVE] Copy transfer did not complete successfully (tracker state: ${tracker?.state})');
      if (mounted) {
        setState(() {
          phoneStatus = _UiMessage(
            'Move cancelled: copy transfer did not complete. All originals are kept on the phone. {error}',
            {'error': tracker?.errorMessage ?? ''},
          );
        });
      }
      return;
    }

    debugPrint('[ELIO_MOVE] Stage: AuthenticatedCopyFinished | Receipts returned: ${receipts.length}/${picked.length}');
    if (receipts.length != picked.length) {
      debugPrint('[ELIO_MOVE] Receipt count mismatch: expected ${picked.length}, got ${receipts.length}');
      if (mounted) {
        setState(() {
          phoneStatus = const _UiMessage(
            'Move blocked: Windows receiver did not return verified receipts for all items.',
          );
        });
      }
      return;
    }

    final store = await _moveJournal();
    final backend = AndroidMediaStoreNativeBackend();
    final coordinator = AndroidMoveCoordinator(
      backend: backend,
      receiptStore: store,
      verifyLocalDestination: false, // Destination is on Windows PC!
    );

    setState(() {
      phoneStatus = const _UiMessage('Copy verified; awaiting Move authorization…');
    });

    debugPrint('[ELIO_MOVE] Stage: BatchMoveStarting | Coordinator executing with ${receipts.length} receipt(s)');
    final Map<String, MoveState> moveResults;
    try {
      moveResults = await coordinator.executeBatchMove(
        receipts: receipts,
        sentItems: sentItems,
        actualPeerFingerprint: fingerprint ?? '',
        actualReceiverFingerprint: receiverPeer.fingerprint,
        trustedReceiverCertificatePem: receiverPeer.certificate,
        confirmBatchMoveWithUser: (_) async => true,
        checkOnReceiver: (list) async {
          if (mounted) {
            setState(
              () => phoneStatus = const _UiMessage(
                'The computer is re-checking the copies…',
              ),
            );
          }
          final session = await AndroidCompanionTransfer.checkForMove(
            host: host.text.trim(),
            port: portNumber,
            identity: await identity(),
            tlsServerName: receiverPeer.dnsName,
            receipts: list,
          );
          return MoveReceiverCheck(
            statuses: session.statuses,
            release: session.release,
          );
        },
        isDryRun: false,
      );
    } catch (error) {
      debugPrint('[ELIO_MOVE] Move stopped: $error');
      if (mounted) {
        setState(
          () => phoneStatus = _UiMessage(
            'Move stopped: {error}. Check the gallery and the Android Trash before trying again.',
            {'error': '$error'},
          ),
        );
      }
      return;
    }

    final trashedCount = moveResults.values.where((s) => s == MoveState.moved).length;
    final retainedCount = moveResults.values.where((s) => s == MoveState.sourceRetained).length;
    final failedCount = moveResults.values.where((s) => s == MoveState.failed).length;
    final uncertainCount = moveResults.values.where((s) => s == MoveState.uncertain).length;

    debugPrint('[ELIO_MOVE] Stage: BatchMoveFinished | trashed=$trashedCount, retained=$retainedCount, failed=$failedCount, uncertain=$uncertainCount, lastError=${coordinator.lastErrorReason}');

    if (mounted) {
      setState(() {
        final rejection = coordinator.lastRejection;
        final check = coordinator.lastReceiverCheckFailure;
        if (check != null) {
          phoneStatus = _UiMessage(moveCheckTemplate(check.status), {
            'name': check.name,
          });
        } else if (rejection != null) {
          phoneStatus = _UiMessage(moveRejectionTemplate(rejection), {
            'name': coordinator.rejectedName ?? '',
          });
        } else if (trashedCount == receipts.length) {
          phoneStatus = _UiMessage(
            'Move completed: {count} item(s) moved to Android system Trash.',
            {'count': '$trashedCount'},
          );
        } else if (retainedCount == receipts.length) {
          final err = coordinator.lastErrorReason;
          if (err != null && (err.contains('User declined') || err.contains('cancelled') || err.contains('denied system permission'))) {
            phoneStatus = const _UiMessage('Move cancelled: original retained.');
          } else if (err != null && err.contains('generation')) {
            phoneStatus = const _UiMessage('Move blocked: source identity changed.');
          } else if (err != null && err.isNotEmpty) {
            phoneStatus = _UiMessage('Move blocked: {reason}', {'reason': err});
          } else {
            phoneStatus = const _UiMessage('Move cancelled: original retained.');
          }
        } else if (failedCount > 0) {
          phoneStatus = _UiMessage(
            'Move failed: Android MediaStore request could not start ({error}).',
            {'error': coordinator.lastErrorReason ?? 'Unknown error'},
          );
        } else {
          phoneStatus = _UiMessage(
            'Move partial: {trashed} trashed, {retained} retained.',
            {'trashed': '$trashedCount', 'retained': '$retainedCount'},
          );
        }
      });
    }
  }

  Widget _buildRecentBatchSummary(
    BuildContext context,
    CompanionTransferLogSession session,
  ) {
    final theme = Theme.of(context);
    final isRu = AppLocalizations.of(context).locale.languageCode == 'ru';
    final isSuccess = session.failedCount == 0 &&
        session.cancelledCount == 0 &&
        session.successfulCount > 0;
    final isFailed = session.failedCount > 0;
    final isCancelled = session.cancelledCount > 0;

    final icon = isSuccess
        ? FluentIcons.checkmark_circle_24_regular
        : (isFailed
            ? FluentIcons.error_circle_24_regular
            : (isCancelled
                ? FluentIcons.dismiss_circle_24_regular
                : FluentIcons.timer_24_regular));

    final color = isSuccess
        ? Colors.green
        : (isFailed || isCancelled
            ? theme.colorScheme.error
            : theme.colorScheme.primary);

    final verifiedBytesStr = TransferFormatting.formatBytes(
      session.verifiedBytes,
      isRussian: isRu,
    );
    final durationStr = TransferFormatting.formatDuration(session.duration);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr('Latest transfer'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                durationStr,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${context.tr('Device')}: ${session.peerDeviceName}',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            context.trf(
              '{completed} of {total} files verified ({bytes})',
              {
                'completed': '${session.successfulCount}',
                'total': '${session.totalFiles}',
                'bytes': verifiedBytesStr,
              },
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final desktop = !Platform.isAndroid && widget.debugPhoneSelection == null;
    final narrow = MediaQuery.sizeOf(context).width < 520;
    final padding = narrow ? 16.0 : 24.0;
    final ownFingerprint = fingerprint;
    final peerFingerprint = peer?.fingerprint;
    final pairingMessage = pairingNote?.render(context);
    final receiverMessage =
        receiverNote?.render(context) ??
        switch (receiver.phase) {
          ListenerPhase.starting => context.tr('Starting receiver…'),
          ListenerPhase.stopping => context.tr('Stopping receiver…'),
          ListenerPhase.failed => _listenerFailure(
            receiver.error,
            receiver.address ?? '—',
            receiver.port ?? 0,
          ).render(context),
          ListenerPhase.listening =>
            receiver.destinationPath == null
                ? context.trf('Receiver is listening on {address}:{port}.', {
                    'address': receiver.address ?? '—',
                    'port': '${receiver.port ?? 0}',
                  })
                : context.trf('Destination: {path}', {
                    'path': receiver.destinationPath!,
                  }),
          ListenerPhase.stopped => context.tr('Receiver is stopped.'),
        };
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Android companion copy')),
        actions: [
          IconButton(
            key: const ValueKey('companion-transfer-log-appbar-btn'),
            icon: const Icon(FluentIcons.history_24_regular),
            tooltip: context.tr('Transfer history'),
            onPressed: () => CompanionTransferHistoryScreen.push(context),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(padding),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    context.tr(
                      'Read-only transfer. Move to Trash is unavailable.',
                    ),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr(
                      'Pairing and receiving use different ports. Pair first; the receiver can then accept files while it is running.',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr(
                      'Both devices must be on the same local network. If the phone cannot connect, allow Elio on Private networks in Windows Firewall; do not disable the firewall.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  if (desktop) ...[
                    CompanionSection(
                      title: context.tr('1. Desktop network address'),
                      children: [
                        Text(
                          context.tr(
                            'Choose the address that belongs to your home Ethernet or Wi-Fi network. VPN and virtual interfaces are marked.',
                          ),
                        ),
                        const SizedBox(height: 12),
                        NetworkAddressSelector(
                          options: addresses,
                          selected: address,
                          enabled: !receiver.isActive,
                          onChanged: (value) => setState(() => address = value),
                          onRefresh: () => unawaited(refreshAddresses()),
                        ),
                        if (addressError != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            addressError!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 16),
                    CompanionSection(
                      title: context.tr('Certificate'),
                      children: [
                        FingerprintCard(
                          title: context.tr(
                            'Desktop certificate SHA-256 fingerprint',
                          ),
                          fingerprint: ownFingerprint,
                          message: identityError,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.tr(
                            'This fingerprint identifies this desktop. Compare it with the paired desktop shown on the phone if you want extra confirmation.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    CompanionSection(
                      title: context.tr('2. Pair the phone'),
                      children: [
                        Text(
                          context.tr(
                            'Pairing uses port 49328 only while pairing is running.',
                          ),
                        ),
                        const SizedBox(height: 8),
                        ListenerStatusCard(
                          phase: ListenerPhase.stopped,
                          statusLabel: peers.isNotEmpty
                              ? context.tr('Ready')
                              : context.tr('Not paired'),
                          statusColor: peers.isNotEmpty
                              ? Colors.green
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                          statusIcon: peers.isNotEmpty
                              ? FluentIcons.checkmark_circle_24_regular
                              : FluentIcons.record_stop_24_regular,
                          title: context.tr('Pairing'),
                          message:
                              pairingMessage ??
                              (peers.isEmpty
                                  ? context.tr(
                                      'No paired devices yet. Start pairing, then enter the address above on the phone.',
                                    )
                                  : context.trf(
                                      'Paired device: {name}. Temporary pairing listener is stopped.',
                                      {
                                        'name': peer?.dnsName ??
                                            peers.first.dnsName,
                                      },
                                    )),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            key: const ValueKey('pairing-start'),
                            onPressed:
                                receiver.isActive || identityError != null
                                ? null
                                : pair,
                            icon: const Icon(FluentIcons.link_24_regular),
                            label: Text(
                              context.tr(
                                peers.isEmpty
                                    ? 'Start pairing'
                                    : 'Pair another device',
                              ),
                            ),
                          ),
                        ),
                        if (peersError != null || identityError != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            peersError ?? identityError!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 16),
                    CompanionSection(
                      title: context.tr('3. Receiver'),
                      children: [
                        Text(
                          context.tr(
                            'The receiver listens on port 49329 until you stop it. It requires a paired phone and an approved destination folder.',
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<TrustedDevice>(
                                key: const ValueKey('receiver-peer'),
                                initialValue: peer,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: context.tr('Select the paired phone'),
                                  border: const OutlineInputBorder(),
                                ),
                                items: [
                                  for (final entry in peers)
                                    DropdownMenuItem(
                                      value: entry,
                                      child: Text(
                                        DeviceNameService.formatPeerLabel(
                                          entry,
                                          peers,
                                          platformFallback: context.tr(
                                            'Android phone',
                                          ),
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                                onChanged: receiver.isActive
                                    ? null
                                    : (value) => setState(() => peer = value),
                              ),
                            ),
                            if (peer != null) ...[
                              const SizedBox(width: 8),
                              IconButton(
                                icon: const Icon(FluentIcons.edit_24_regular),
                                tooltip: context.tr('Rename device'),
                                onPressed:
                                    receiver.isActive ? null : _renamePeer,
                              ),
                            ],
                          ],
                        ),
                        if (peers.isEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            context.tr(
                              'Pair a phone before starting the receiver.',
                            ),
                          ),
                        ],
                        if (peer != null) ...[
                          const SizedBox(height: 12),
                          FingerprintCard(
                            title: context.tr('Peer certificate SHA-256'),
                            fingerprint: peerFingerprint,
                          ),
                        ],
                        const SizedBox(height: 16),
                        TextField(
                          key: const ValueKey('receiver-port'),
                          controller: port,
                          enabled: !receiver.isActive,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: context.tr('Receiver port'),
                            border: const OutlineInputBorder(),
                            errorText: portError,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          destination?.path ??
                              context.tr('No destination folder selected.'),
                          key: const ValueKey('receiver-destination'),
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 48,
                          child: OutlinedButton.icon(
                            key: const ValueKey('receiver-destination-button'),
                            onPressed: receiver.isActive
                                ? null
                                : chooseDestination,
                            icon: const Icon(FluentIcons.folder_open_24_regular),
                            label: Text(
                              context.tr('Choose destination folder'),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        SwitchListTile(
                          key: const ValueKey('receiver-per-file-switch'),
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 4),
                          title: Text(
                            context.tr('Strict per-file approval'),
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          subtitle: Text(
                            context.tr(
                              'Prompt for every single file even during batch transfers',
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          value: strictPerFileApproval,
                          onChanged: (val) {
                            setState(() {
                              strictPerFileApproval = val;
                              receiver.strictPerFileApproval = val;
                            });
                          },
                        ),
                        const SizedBox(height: 12),
                        ListenerStatusCard(
                          phase: receiver.phase,
                          title: context.tr('Receiver'),
                          address: receiver.address,
                          port: receiver.port,
                          message: receiverMessage,
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 48,
                          child: receiver.isActive
                              ? OutlinedButton.icon(
                                  key: const ValueKey('receiver-stop'),
                                  onPressed:
                                      receiver.phase == ListenerPhase.stopping
                                      ? null
                                      : stopReceiving,
                                  icon: const Icon(FluentIcons.record_stop_24_regular),
                                  label: Text(context.tr('Stop receiver')),
                                )
                              : FilledButton.icon(
                                  key: const ValueKey('receiver-start'),
                                  onPressed:
                                      peer == null ||
                                          destination == null ||
                                          address == null ||
                                          portError != null ||
                                          identityError != null
                                      ? null
                                      : startReceiving,
                                  icon: const Icon(FluentIcons.play_24_regular),
                                  label: Text(
                                    context.tr('Start read-only receiver'),
                                  ),
                                ),
                        ),
                        if (peer == null || destination == null) ...[
                          const SizedBox(height: 8),
                          Text(
                            peer == null
                                ? context.tr('Pair with the phone first.')
                                : context.tr('No destination folder selected.'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 16),
                    CompanionSection(
                      title: context.tr('Incoming transfers'),
                      children: [
                        if (tracker != null && _isTrackerActive(tracker!)) ...[
                          CompanionTransferProgressCard(
                            tracker: tracker!,
                            onCancel: () {
                              receiver.stop();
                            },
                            onViewDetails: currentLogSession != null
                                ? () => CompanionTransferLogScreen.show(
                                      context,
                                      currentLogSession!,
                                    )
                                : null,
                          ),
                          const SizedBox(height: 12),
                        ],
                        Builder(
                          builder: (context) {
                            final recentSession = CompanionTransferLogStore.instance.sessions
                                .where((s) => s.isReceiver)
                                .lastOrNull;
                            if (recentSession != null) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildRecentBatchSummary(context, recentSession),
                                  const SizedBox(height: 12),
                                ],
                              );
                            } else if (tracker == null || !_isTrackerActive(tracker!)) {
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(
                                  context.tr(
                                    'No incoming transfers yet. Approved files appear here.',
                                  ),
                                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              );
                            }
                            return const SizedBox.shrink();
                          },
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: const ValueKey('incoming-transfer-history-button'),
                            onPressed: () => CompanionTransferHistoryScreen.push(context),
                            icon: const Icon(FluentIcons.history_24_regular),
                            label: Text(context.tr('Transfer history')),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    CompanionSection(
                      title: context.tr('Phone originals'),
                      children: [
                        Text(
                          context.tr(
                            'Select a paired computer to copy originals.',
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<TrustedDevice>(
                                key: const ValueKey('phone-peer'),
                                initialValue: peer,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: context.tr('Paired computer'),
                                  border: const OutlineInputBorder(),
                                ),
                                items: [
                                  for (final entry in peers)
                                    DropdownMenuItem(
                                      value: entry,
                                      child: Text(
                                        DeviceNameService.formatPeerLabel(
                                          entry,
                                          peers,
                                          platformFallback: context.tr(
                                            'Windows PC',
                                          ),
                                          includeEndpoint: true,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                                onChanged: sending
                                    ? null
                                    : (value) {
                                        setState(() {
                                          peer = value;
                                          if (value != null) {
                                            _syncPeerEndpoint(value);
                                          }
                                        });
                                      },
                              ),
                            ),
                            if (peer != null) ...[
                              const SizedBox(width: 8),
                              IconButton(
                                icon: const Icon(FluentIcons.edit_24_regular),
                                tooltip: context.tr('Rename paired computer'),
                                onPressed: sending ? null : _renamePeer,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 48,
                          child: OutlinedButton.icon(
                            key: const ValueKey('phone-pair'),
                            onPressed: sending ? null : pair,
                            icon: const Icon(FluentIcons.link_24_regular),
                            label: Text(
                              peers.isEmpty
                                  ? context.tr('Pair devices')
                                  : context.tr('Pair another computer'),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Card(
                          elevation: 0,
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest
                              .withValues(alpha: 0.5),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  host.text.trim().isNotEmpty
                                      ? FluentIcons.wifi_settings_20_regular
                                      : FluentIcons.wifi_off_20_regular,
                                  size: 20,
                                  color: host.text.trim().isNotEmpty
                                      ? Colors.green
                                      : Theme.of(context).colorScheme.outline,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    host.text.trim().isNotEmpty
                                        ? context.trf(
                                            'Target endpoint: {host}:{port}',
                                            {
                                              'host': host.text.trim(),
                                              'port': port.text.trim(),
                                            },
                                          )
                                        : context.tr(
                                            'No desktop endpoint set. Configure below.',
                                          ),
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        ExpansionTile(
                          key: const ValueKey('phone-advanced-network'),
                          title: Text(
                            context.tr('Advanced network settings'),
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          subtitle: Text(
                            context.tr(
                              'Manual IP/port override and certificates',
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 8,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TextField(
                                    key: const ValueKey('phone-host'),
                                    controller: host,
                                    enabled: !sending,
                                    keyboardType: TextInputType.url,
                                    decoration: InputDecoration(
                                      labelText: context.tr('Desktop address'),
                                      border: const OutlineInputBorder(),
                                    ),
                                    onChanged: (_) => setState(() {}),
                                  ),
                                  const SizedBox(height: 12),
                                  TextField(
                                    key: const ValueKey('phone-port'),
                                    controller: port,
                                    enabled: !sending,
                                    keyboardType: TextInputType.number,
                                    decoration: InputDecoration(
                                      labelText: context.tr(
                                        'Companion port (default 49329)',
                                      ),
                                      border: const OutlineInputBorder(),
                                      errorText: portError,
                                    ),
                                    onChanged: (_) => setState(() {}),
                                  ),
                                  if (peer != null) ...[
                                    const SizedBox(height: 12),
                                    FingerprintCard(
                                      title: context.tr(
                                        'Peer certificate SHA-256',
                                      ),
                                      fingerprint: peerFingerprint,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 48,
                          child: OutlinedButton.icon(
                            key: const ValueKey('phone-select'),
                            onPressed: sending || selecting ? null : select,
                            icon: const Icon(FluentIcons.image_multiple_24_regular),
                            label: Text(context.tr('Select phone originals')),
                          ),
                        ),
                        if (picked.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Card(
                            elevation: 0,
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest
                                .withValues(alpha: 0.5),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    FluentIcons.image_multiple_24_regular,
                                    size: 20,
                                    color: Theme.of(context).colorScheme.primary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      context.trf(
                                        'Selected: {count} ({size})',
                                        {
                                          'count': '${picked.length}',
                                          'size': TransferFormatting.formatBytes(
                                            picked.fold<int>(
                                              0,
                                              (sum, item) =>
                                                  sum +
                                                  ((item['size'] as num?)?.toInt() ??
                                                      0),
                                            ),
                                            isRussian:
                                                AppLocalizations.of(context)
                                                    .locale
                                                    .languageCode ==
                                                'ru',
                                          ),
                                        },
                                      ),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            key: const ValueKey('phone-copy'),
                            onPressed: sending || portError != null
                                ? null
                                : send,
                            icon: const Icon(FluentIcons.copy_24_regular),
                            label: Text(context.tr('Copy selected originals')),
                          ),
                        ),
                        if (picked.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 48,
                            child: OutlinedButton.icon(
                              key: const ValueKey('phone-move'),
                              onPressed: sending || portError != null
                                  ? null
                                  : _startMoveFlow,
                              icon: const Icon(FluentIcons.arrow_move_24_regular),
                              label: Text(
                                context.trf('Move to computer ({count})', {
                                  'count': '${picked.length}',
                                }),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            context.tr(
                              'Move sends originals to the Android Trash only after the computer has verified and locked the copies.',
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                        if (tracker != null) ...[
                          const SizedBox(height: 14),
                          CompanionTransferProgressCard(
                            tracker: tracker!,
                            onCancel: () {
                              active?.cancel();
                              unawaited(channel.invokeMethod<void>('cancel'));
                            },
                            onViewDetails: currentLogSession != null
                                ? () => CompanionTransferLogScreen.show(
                                      context,
                                      currentLogSession!,
                                    )
                                : null,
                          ),
                        ],
                        if (phoneStatus != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            phoneStatus!.render(context),
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
