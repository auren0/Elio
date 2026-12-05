import '../../l10n/app_localizations.dart';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'dart:io';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/transfers/network_transfer.dart';
import '../../core/transfers/receiving_service.dart';
import '../../core/transfers/receive_file.dart';
import '../../core/security/device_identity.dart';
import '../../core/security/trusted_devices.dart';
import 'pairing_screen.dart';

class TransferScreen extends StatefulWidget {
  const TransferScreen({super.key, this.selectedFile});
  final PlatformFile? selectedFile;

  @override
  State<TransferScreen> createState() => _TransferScreenState();
}

class _TransferScreenState extends State<TransferScreen> {
  final host = TextEditingController();
  final fingerprint = TextEditingController();
  final port = TextEditingController(text: '49327');
  List<int>? certificate, privateKey, peerCa;
  String? directory;
  List<TrustedDevice> peers = [];
  String? selectedPeer;
  ReceivingService? receiver;
  NetworkCancellation? cancellation;
  bool busy = false;
  String status = 'Pair devices to start a secure transfer.';
  double? progress;

  @override
  void initState() {
    super.initState();
    loadPeers();
  }

  Future<void> loadPeers({String? selectedDnsName}) async {
    try {
      final devices = await TrustedDeviceStore().list();
      if (mounted) {
        setState(() {
          peers = devices;
          if (selectedDnsName != null &&
              devices.any((device) => device.dnsName == selectedDnsName)) {
            selectedPeer = selectedDnsName;
          } else if (!devices.any((device) => device.dnsName == selectedPeer)) {
            selectedPeer = devices.isEmpty ? null : devices.first.dnsName;
          }
        });
      }
    } catch (error) {
      showError(error);
    }
  }

  Future<void> pairDevices() async {
    final result = await Navigator.of(context).push<TrustedDevice>(
      MaterialPageRoute<TrustedDevice>(builder: (_) => const PairingScreen()),
    );
    await loadPeers(selectedDnsName: result?.dnsName);
    if (result != null && mounted) {
      setState(() {
        status = 'Pairing completed successfully. Device added.';
      });
    }
  }

  @override
  void dispose() {
    cancellation?.cancel();
    receiver?.stop();
    host.dispose();
    fingerprint.dispose();
    port.dispose();
    super.dispose();
  }

  Future<void> importCredential(int kind) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['pem', 'crt', 'key'],
      );
      if (file == null) return;
      final data = <int>[];
      await for (final chunk in file.readAsByteStream()) {
        if (data.length + chunk.length > 65536) {
          throw const FormatException('Credential is too large');
        }
        data.addAll(chunk);
      }
      if (!mounted) return;
      setState(() {
        if (kind == 0) certificate = data;
        if (kind == 1) privateKey = data;
        if (kind == 2) peerCa = data;
      });
    } catch (error) {
      showError(error);
    }
  }

  void showError(Object error) {
    debugPrint('Transfer failed: $error');
    if (mounted) {
      setState(() {
        status = error is TransferCancelled
            ? 'Transfer cancelled.'
            : error is TransferRejected
            ? 'Transfer declined.'
            : error is SocketException || error is HandshakeException
            ? 'Connection failed. Check the connection and try again.'
            : error is FileSystemException
            ? 'Could not access the file or folder. Check permissions and try again.'
            : 'Transfer failed. Check the settings and try again.';
        busy = false;
        progress = null;
      });
    }
  }

  Future<TransferIdentity> identity() async {
    if (selectedPeer != null) {
      final devices = await TrustedDeviceStore().list();
      final peer = devices.firstWhere(
        (device) => device.dnsName == selectedPeer,
      );
      final own = await DeviceIdentityStore().loadOrCreate();
      return TransferIdentity(
        certificate: utf8.encode(own.certificate),
        privateKey: utf8.encode(own.privateKey),
        trustedCa: utf8.encode(peer.certificate),
        peerSha256: peer.fingerprint,
      );
    }
    if (certificate == null || privateKey == null || peerCa == null) {
      throw StateError(
        'Import your certificate, private key and the peer CA first.',
      );
    }
    return TransferIdentity(
      certificate: certificate!,
      privateKey: privateKey!,
      trustedCa: peerCa!,
      peerSha256: fingerprint.text.trim().toLowerCase().replaceAll(':', ''),
    );
  }

  int get portNumber {
    final value = int.tryParse(port.text);
    if (value == null || value < 1 || value > 65535) {
      throw const FormatException('Invalid port');
    }
    return value;
  }

  Future<bool> approve(String name, int size) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: Text(context.tr('Accept incoming file?')),
            content: Text('$name\n$size ${context.tr('bytes')}'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.tr('Decline')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.tr('Accept')),
              ),
            ],
          ),
        ) ??
        false;
  }

  void updateProgress(int current, int total) {
    if (mounted) {
      setState(() {
        progress = total == 0 ? 1 : current / total;
        status = '$current / $total bytes';
      });
    }
  }

  Future<void> startReceiving() async {
    try {
      final configured = await identity();
      if (!mounted) return;
      final target = await FilePicker.getDirectoryPath(
        dialogTitle: context.tr('Choose where received files will be saved'),
      );
      if (target == null || !mounted) return;
      setState(() {
        busy = true;
        status = 'Starting receiver…';
      });
      final service = await ReceivingService.start(
        address: InternetAddress.anyIPv4,
        port: portNumber,
        identity: configured,
        destination: Directory(target),
        maxBytes: 100 * 1024 * 1024 * 1024,
        onOffer: (file) => approve(file.name, file.size),
        onProgress: updateProgress,
        onComplete: (file) {
          if (mounted) {
            setState(() {
              status = 'Saved: ${file.path}';
              progress = 1;
            });
          }
        },
        onError: (error, _) => showError(error),
      );
      if (!mounted) {
        await service.stop();
        return;
      }
      setState(() {
        receiver = service;
        directory = target;
        busy = false;
        status = 'Receiving on port ${service.port}. Save location: $target';
      });
    } catch (error) {
      showError(error);
    }
  }

  Future<void> stopReceiving() async {
    final service = receiver;
    if (service == null) return;
    setState(() {
      busy = true;
    });
    await service.stop();
    if (mounted) {
      setState(() {
        receiver = null;
        busy = false;
        progress = null;
        status = 'Receiving stopped.';
      });
    }
  }

  Future<void> send() async {
    try {
      final configured = await identity();
      final selected = widget.selectedFile;
      if (selected?.path == null) {
        throw StateError('The selected file has no readable local path.');
      }
      final address = host.text.trim();
      if (InternetAddress.tryParse(address) == null) {
        throw const FormatException('Enter a valid IP address.');
      }
      final token = NetworkCancellation();
      setState(() {
        cancellation = token;
        busy = true;
        progress = null;
        status = 'Connecting and waiting for approval…';
      });
      await NetworkTransfer.send(
        host: address,
        port: portNumber,
        identity: configured,
        tlsServerName: selectedPeer,
        file: File(selected!.path!),
        name: selected.name,
        cancellation: token,
        onProgress: updateProgress,
      );
      if (mounted) {
        setState(() {
          status = 'Transfer complete.';
          progress = 1;
        });
      }
    } catch (error) {
      showError(error);
    } finally {
      if (mounted) {
        setState(() {
          cancellation = null;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('Secure transfer')),
      actions: [
        TextButton.icon(
          onPressed: busy || receiver != null ? null : pairDevices,
          icon: const Icon(FluentIcons.phone_desktop_24_regular),
          label: Text(context.tr('Pair devices')),
        ),
      ],
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (peers.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const ValueKey('transfer-peer-selector'),
                isExpanded: true,
                initialValue: selectedPeer ?? '',
                decoration: InputDecoration(
                  labelText: context.tr('Paired device'),
                  border: const OutlineInputBorder(),
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(context.tr('Manual credentials')),
                  ),
                  for (final peer in peers)
                    DropdownMenuItem(
                      value: peer.dnsName,
                      child: Text(
                        peer.dnsName,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: busy || receiver != null
                    ? null
                    : (value) => setState(
                        () => selectedPeer = value == '' ? null : value,
                      ),
              ),
              const SizedBox(height: 16),
            ],
            if (selectedPeer == null) ...[
              Text(
                context.tr(
                  'For manual setup, import your certificate, private key and the peer CA. Verify the peer fingerprint using a trusted channel. Paired devices use saved credentials automatically.',
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: busy || receiver != null
                        ? null
                        : () => importCredential(0),
                    child: Text(
                      context.tr(
                        certificate == null
                            ? 'Import certificate'
                            : 'Certificate loaded',
                      ),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: busy || receiver != null
                        ? null
                        : () => importCredential(1),
                    child: Text(
                      context.tr(
                        privateKey == null
                            ? 'Import private key'
                            : 'Private key loaded',
                      ),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: busy || receiver != null
                        ? null
                        : () => importCredential(2),
                    child: Text(
                      context.tr(
                        peerCa == null ? 'Import peer CA' : 'Peer CA loaded',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: fingerprint,
                enabled: !busy && receiver == null,
                decoration: InputDecoration(
                  labelText: context.tr(
                    'Verified peer certificate SHA-256 fingerprint',
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
            ],
            TextField(
              controller: port,
              enabled: !busy && receiver == null,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: context.tr('Port'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            if (widget.selectedFile != null) ...[
              TextField(
                controller: host,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: context.tr('Receiver IP address'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Text('${context.tr('Selected')}: ${widget.selectedFile!.name}'),
              const SizedBox(height: 12),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: busy ? null : send,
                  icon: const Icon(FluentIcons.send_24_regular),
                  label: Text(context.tr('Send file')),
                ),
              ),
            ] else ...[
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: busy
                      ? null
                      : (receiver == null ? startReceiving : stopReceiving),
                  icon: const Icon(FluentIcons.arrow_download_24_regular),
                  label: Text(
                    context.tr(
                      receiver == null ? 'Enable receiving' : 'Stop receiving',
                    ),
                  ),
                ),
              ),
              if (receiver != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: receiver!.cancelTransfer,
                  child: Text(context.tr('Cancel current transfer')),
                ),
              ],
              if (directory != null) ...[
                const SizedBox(height: 12),
                Text('${context.tr('Save location')}: $directory'),
              ],
            ],
            if (cancellation != null) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: cancellation!.cancel,
                child: Text(context.tr('Cancel transfer')),
              ),
            ],
            const SizedBox(height: 16),
            Text(context.tr(status)),
            if (progress != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(value: progress),
              ),
          ],
        ),
      ),
    ),
  );
}
