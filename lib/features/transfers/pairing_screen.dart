import 'dart:async';
import 'dart:io';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../core/security/device_identity.dart';
import '../../core/security/device_name.dart';
import '../../core/security/pairing.dart';
import '../../core/security/trusted_devices.dart';
import '../../core/transfers/companion_receiver.dart';
import '../../core/transfers/network_addresses.dart';
import '../../l10n/app_localizations.dart';
import 'companion_widgets.dart';

class _UiMessage {
  const _UiMessage(this.template, [this.args = const {}]);
  final String template;
  final Map<String, String> args;
  String render(BuildContext context) => context.trf(template, args);
}

enum PairingUiState {
  initial,
  starting,
  waitingForPeer,
  codeDisplayed,
  waitingForConfirmation,
  completed,
  cancelled,
  stopped,
  failed,
}

class PairingScreen extends StatefulWidget {
  const PairingScreen({
    super.key,
    this.port = 49328,
    this.autoStartListening = false,
    this.bindAddress,
  });

  /// Production uses the fixed pairing port; tests may supply a free port.
  final int port;
  final bool autoStartListening;
  final String? bindAddress;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final host = TextEditingController();
  PairingSession? session;
  DialogRoute<bool>? confirmationRoute;
  NavigatorState? confirmationNavigator;
  DeviceIdentity? _identity;
  String? fingerprint;
  String? identityError;
  List<NetworkAddressOption> addresses = [];
  NetworkAddressOption? address;
  String? addressError;
  ListenerPhase phase = ListenerPhase.stopped;
  PairingUiState pairingState = PairingUiState.initial;
  String? listenAddress;
  int? listenPort;
  _UiMessage? note;
  TrustedDevice? pairedPeer;
  bool connecting = false;
  bool cancelled = false;
  bool _startedAuto = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      final identity = await DeviceIdentityStore().loadOrCreate();
      if (!mounted) return;
      setState(() {
        _identity = identity;
        fingerprint = identity.fingerprint;
        identityError = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() => identityError = '$error');
      }
    }
    await refreshAddresses();
    if (!mounted) return;
    if (widget.autoStartListening && !Platform.isAndroid && !_startedAuto) {
      _startedAuto = true;
      await startPairing();
    }
  }

  Future<void> refreshAddresses() async {
    try {
      final found = await discoverNetworkAddresses();
      if (!mounted) return;
      setState(() {
        addresses = found;
        final preferred = widget.bindAddress;
        NetworkAddressOption? match;
        if (preferred != null) {
          match = found
              .where((entry) => entry.address == preferred)
              .firstOrNull;
          match ??= NetworkAddressOption(
            interfaceName: '',
            address: preferred,
            isPrivate: isPrivateIpv4(preferred),
            isVirtual: false,
          );
        }
        final previous = address?.key;
        address =
            match ??
            found.where((entry) => entry.key == previous).firstOrNull ??
            found.firstOrNull;
        if (match != null && !found.any((entry) => entry.key == match!.key)) {
          addresses = [...found, match];
        }
        addressError = found.isEmpty && preferred == null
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
            {'address': widget.bindAddress ?? '—'},
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    session?.cancel();
    host.dispose();
    super.dispose();
  }

  Future<bool> confirm(TrustedDevice peer, String code) async {
    if (!mounted) return false;
    final navigator = Navigator.of(context);
    final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Confirm pairing request')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (peer.deviceName != null && peer.deviceName!.isNotEmpty) ...[
                Text(
                  context.trf('Device: {name}', {'name': peer.deviceName!}),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
              ],
              SelectableText(
                context.trf(
                  'Compare this code with the other device:\n\n{code}\n\nPeer certificate SHA-256:\n{fingerprint}\n\nOnly confirm if the codes match.',
                  {'code': code, 'fingerprint': peer.fingerprint},
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Decline')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('Codes match')),
          ),
        ],
      ),
    );
    confirmationNavigator = navigator;
    confirmationRoute = route;
    return await navigator.push(route) ?? false;
  }

  _UiMessage _pairingFailure(Object error, String bindAddress, int bindPort) {
    final code = error is SocketException ? error.osError?.errorCode : null;
    final detail = '$error'.toLowerCase();
    if (code == 10048 ||
        code == 10013 ||
        detail.contains('bind') ||
        detail.contains('already in use')) {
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
    return _UiMessage('Pairing failed: {error}', {'error': '$error'});
  }

  Future<void> startPairing() async {
    if (phase == ListenerPhase.starting ||
        phase == ListenerPhase.listening ||
        phase == ListenerPhase.stopping) {
      return;
    }
    final selected = address;
    if (selected == null) {
      setState(() {
        phase = ListenerPhase.failed;
        note = const _UiMessage(
          'No local IPv4 address was found. Connect to the local network and refresh.',
        );
      });
      return;
    }
    final identity = _identity;
    if (identity == null) {
      setState(() {
        phase = ListenerPhase.failed;
        note = _UiMessage('Certificate could not be loaded: {error}', {
          'error': identityError ?? '—',
        });
      });
      return;
    }
    final localName = await DeviceNameService.getLocalDeviceName();
    final current = PairingSession(
      identity: identity,
      trust: TrustedDeviceStore(),
      confirm: confirm,
      localDeviceName: localName,
    );
    session = current;
    cancelled = false;
    setState(() {
      phase = ListenerPhase.starting;
      pairingState = PairingUiState.starting;
      listenAddress = selected.address;
      listenPort = widget.port;
      note = const _UiMessage('Pairing mode started.');
      pairedPeer = null;
    });
    try {
      final peer = await current.listen(
        InternetAddress(selected.address),
        widget.port,
        onListening: (port) {
          if (mounted) {
            setState(() {
              phase = ListenerPhase.listening;
              pairingState = PairingUiState.waitingForPeer;
              listenPort = port;
              note = null;
            });
          }
        },
        onStep: (step) {
          if (!mounted) return;
          setState(() {
            switch (step) {
              case PairingStep.starting:
                pairingState = PairingUiState.starting;
                note = const _UiMessage('Pairing mode started.');
              case PairingStep.waitingForPeer:
                pairingState = PairingUiState.waitingForPeer;
                note = null;
              case PairingStep.connected:
                break;
              case PairingStep.codeDisplayed:
                pairingState = PairingUiState.codeDisplayed;
                note = const _UiMessage(
                  'Verification code displayed. Waiting for confirmation…',
                );
              case PairingStep.waitingForConfirmation:
                pairingState = PairingUiState.waitingForConfirmation;
                note = const _UiMessage('Waiting for confirmation…');
              case PairingStep.savingTrust:
                note = const _UiMessage('Trusted device saved.');
              case PairingStep.completed:
                pairingState = PairingUiState.completed;
                note = const _UiMessage(
                  'Pairing completed successfully. Device added.',
                );
            }
          });
        },
      );
      if (!mounted) return;
      setState(() {
        phase = ListenerPhase.stopped;
        pairingState = PairingUiState.completed;
        pairedPeer = peer;
        note = const _UiMessage(
          'Pairing completed successfully. Device added.',
        );
      });
    } on TimeoutException {
      if (mounted) {
        setState(() {
          phase = ListenerPhase.failed;
          pairingState = PairingUiState.failed;
          note = const _UiMessage('Pairing expired. Start pairing again.');
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (pairingState == PairingUiState.stopped) {
            phase = ListenerPhase.stopped;
            note = const _UiMessage('Pairing mode stopped without completion.');
          } else if (cancelled) {
            phase = ListenerPhase.stopped;
            pairingState = PairingUiState.cancelled;
            note = const _UiMessage('Pairing canceled by user.');
          } else {
            phase = ListenerPhase.failed;
            pairingState = PairingUiState.failed;
            note = _pairingFailure(error, selected.address, widget.port);
          }
        });
      }
    } finally {
      session = null;
      if (mounted && phase == ListenerPhase.listening) {
        setState(() => phase = ListenerPhase.stopped);
      }
    }
  }

  Future<void> stopPairing() async {
    cancelled = true;
    session?.cancel();
    setState(() {
      phase = ListenerPhase.stopping;
      pairingState = PairingUiState.stopped;
      note = const _UiMessage('Pairing mode stopped without completion.');
    });
    await Future<void>.delayed(const Duration(milliseconds: 1));
    if (mounted && phase == ListenerPhase.stopping) {
      setState(() => phase = ListenerPhase.stopped);
    }
  }

  Future<void> connect() async {
    if (InternetAddress.tryParse(host.text.trim()) == null) {
      setState(() => note = const _UiMessage('Enter a valid IP address.'));
      return;
    }
    final identity = _identity;
    if (identity == null) {
      setState(
        () => note = _UiMessage('Certificate could not be loaded: {error}', {
          'error': identityError ?? '—',
        }),
      );
      return;
    }
    final localName = await DeviceNameService.getLocalDeviceName();
    final current = PairingSession(
      identity: identity,
      trust: TrustedDeviceStore(),
      confirm: confirm,
      localDeviceName: localName,
    );
    session = current;
    cancelled = false;
    setState(() {
      connecting = true;
      pairingState = PairingUiState.starting;
      note = const _UiMessage('Pairing mode started.');
    });
    try {
      final peer = await current.connect(
        host.text.trim(),
        widget.port,
        onStep: (step) {
          if (!mounted) return;
          setState(() {
            switch (step) {
              case PairingStep.starting:
                pairingState = PairingUiState.starting;
                note = const _UiMessage('Pairing mode started.');
              case PairingStep.waitingForPeer:
              case PairingStep.connected:
                break;
              case PairingStep.codeDisplayed:
                pairingState = PairingUiState.codeDisplayed;
                note = const _UiMessage(
                  'Verification code displayed. Waiting for confirmation…',
                );
              case PairingStep.waitingForConfirmation:
                pairingState = PairingUiState.waitingForConfirmation;
                note = const _UiMessage('Waiting for confirmation…');
              case PairingStep.savingTrust:
                note = const _UiMessage('Trusted device saved.');
              case PairingStep.completed:
                pairingState = PairingUiState.completed;
                note = const _UiMessage(
                  'Pairing completed successfully. Device added.',
                );
            }
          });
        },
      );
      if (!mounted) return;
      setState(() {
        phase = ListenerPhase.stopped;
        pairingState = PairingUiState.completed;
        pairedPeer = peer;
        note = const _UiMessage(
          'Pairing completed successfully. Device added.',
        );
      });
    } on TimeoutException {
      if (mounted) {
        setState(() {
          phase = ListenerPhase.failed;
          pairingState = PairingUiState.failed;
          note = const _UiMessage('Pairing expired. Start pairing again.');
        });
      }
    } on PairingUnavailable {
      if (mounted && !cancelled) {
        setState(() {
          phase = ListenerPhase.failed;
          pairingState = PairingUiState.failed;
          note = const _UiMessage(
            'Pairing is not running on the computer. On the computer open Elio and press Start pairing, check that both devices are on the same Wi-Fi and that the address is correct, then try again.',
          );
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (pairingState == PairingUiState.stopped) {
            phase = ListenerPhase.stopped;
            note = const _UiMessage('Pairing mode stopped without completion.');
          } else if (cancelled) {
            phase = ListenerPhase.stopped;
            pairingState = PairingUiState.cancelled;
            note = const _UiMessage('Pairing canceled by user.');
          } else {
            phase = ListenerPhase.failed;
            pairingState = PairingUiState.failed;
            note = _UiMessage('Pairing failed: {error}', {'error': '$error'});
          }
        });
      }
    } finally {
      session = null;
      if (mounted) setState(() => connecting = false);
    }
  }

  Future<void> cancel() async {
    cancelled = true;
    session?.cancel();
    setState(() {
      phase = ListenerPhase.stopped;
      pairingState = PairingUiState.cancelled;
      note = const _UiMessage('Pairing canceled by user.');
    });
  }

  void done() {
    final peer = pairedPeer;
    Navigator.of(context).pop(peer);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = !Platform.isAndroid;
    final narrow = MediaQuery.sizeOf(context).width < 520;
    final padding = narrow ? 16.0 : 24.0;
    final statusMessage =
        note?.render(context) ??
        switch (phase) {
          ListenerPhase.starting => context.tr('Starting pairing…'),
          ListenerPhase.listening =>
            listenAddress == null || listenPort == null
                ? context.tr('Pairing is listening…')
                : context.trf(
                    'Pairing is listening on {address}:{port}. On the phone, enter this address and connect. Waiting for a request…',
                    {'address': listenAddress!, 'port': '${listenPort!}'},
                  ),
          ListenerPhase.stopping => context.tr('Stopping pairing…'),
          ListenerPhase.failed => context.tr('Pairing failed.'),
          ListenerPhase.stopped =>
            pairedPeer != null
                ? context.tr('Pairing completed successfully. Device added.')
                : (pairingState == PairingUiState.stopped
                    ? context.tr('Pairing mode stopped without completion.')
                    : (pairingState == PairingUiState.cancelled
                        ? context.tr('Pairing canceled by user.')
                        : context.tr('Pairing is stopped.'))),
        };
    return PopScope<TrustedDevice>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(pairedPeer);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(context.tr('Pair devices')),
          leading: BackButton(
            onPressed: () => Navigator.of(context).pop(pairedPeer),
          ),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(padding),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      desktop
                          ? context.tr(
                              'On the desktop, start pairing. On the phone, enter the desktop address shown there and tap Connect.',
                            )
                          : context.tr(
                              'On the desktop, start pairing. On the phone, enter the desktop address shown there and tap Connect.',
                            ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.tr(
                        'Pairing uses port 49328 and runs only while this screen is listening.',
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${context.tr('Pairing port')}: ${widget.port}',
                      key: const ValueKey('pairing-port'),
                    ),
                    const SizedBox(height: 16),
                    if (desktop) ...[
                      CompanionSection(
                        title: context.tr('Desktop network address'),
                        children: [
                          NetworkAddressSelector(
                            options: addresses,
                            selected: address,
                            enabled:
                                phase != ListenerPhase.listening &&
                                phase != ListenerPhase.starting &&
                                phase != ListenerPhase.stopping,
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
                            fingerprint: fingerprint,
                            message: identityError,
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      CompanionSection(
                        title: context.tr('Desktop pairing'),
                        children: [
                          ListenerStatusCard(
                            phase: phase,
                            statusLabel: pairedPeer != null
                                ? context.tr('Completed')
                                : (pairingState == PairingUiState.stopped
                                    ? context.tr('Stopped')
                                    : null),
                            statusColor: pairedPeer != null ? Colors.green : null,
                            statusIcon: pairedPeer != null
                                ? FluentIcons.checkmark_circle_24_regular
                                : null,
                            title: context.tr('Pairing'),
                            address: pairedPeer != null ? null : listenAddress,
                            port: pairedPeer != null ? null : listenPort,
                            message: statusMessage,
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 48,
                            child:
                                phase == ListenerPhase.listening ||
                                    phase == ListenerPhase.starting
                                ? OutlinedButton.icon(
                                    key: const ValueKey('pairing-stop'),
                                    onPressed: phase == ListenerPhase.starting
                                        ? null
                                        : stopPairing,
                                    icon: const Icon(FluentIcons.record_stop_24_regular),
                                    label: Text(context.tr('Stop pairing')),
                                  )
                                : FilledButton.icon(
                                    key: const ValueKey('pairing-start'),
                                    onPressed:
                                        identityError != null ||
                                            _identity == null ||
                                            address == null
                                        ? null
                                        : startPairing,
                                    icon: const Icon(FluentIcons.link_24_regular),
                                    label: Text(
                                      context.tr(
                                        pairedPeer != null
                                            ? 'Start pairing again'
                                            : 'Start pairing',
                                      ),
                                    ),
                                  ),
                          ),
                          if (pairedPeer != null) ...[
                            const SizedBox(height: 12),
                            FingerprintCard(
                              title: context.tr('Peer certificate SHA-256'),
                              fingerprint: pairedPeer!.fingerprint,
                            ),
                            const SizedBox(height: 16),
                            CompanionSection(
                              title: context.tr('Next steps to receive files'),
                              children: [
                                Text(
                                  context.tr('1. The phone is paired.'),
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '2. The pairing listener may now be stopped normally (TCP 49328 is closed).',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '3. Select the paired Android phone in the receiver.',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '4. Choose an approved destination folder.',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '5. Start the read-only receiver on TCP 49329.',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '6. Confirm the receiver displays its actual Listening state.',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '7. Select and send a file from Android.',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '8. Approve the exact incoming file on desktop.',
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  context.tr(
                                    '9. Verify the completed copy.',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 16),
                      CompanionSection(
                        title: context.tr('Connect to another device'),
                        children: [
                          TextField(
                            key: const ValueKey('pairing-host'),
                            controller: host,
                            enabled: !connecting,
                            decoration: InputDecoration(
                              labelText: context.tr(
                                'Receiving device IP address',
                              ),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 48,
                            child: OutlinedButton.icon(
                              key: const ValueKey('pairing-connect'),
                              onPressed: connecting || _identity == null
                                  ? null
                                  : connect,
                              icon: const Icon(FluentIcons.link_24_regular),
                              label: Text(context.tr('Connect')),
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      CompanionSection(
                        title: context.tr('Pair devices'),
                        children: [
                          Text(
                            context.tr(
                              'On the desktop, start pairing. On the phone, enter the desktop address shown there and tap Connect.',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            key: const ValueKey('pairing-host'),
                            controller: host,
                            enabled: !connecting,
                            decoration: InputDecoration(
                              labelText: context.tr(
                                'Receiving device IP address',
                              ),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 48,
                            child: FilledButton.icon(
                              key: const ValueKey('pairing-connect'),
                              onPressed: connecting || _identity == null
                                  ? null
                                  : connect,
                              icon: const Icon(FluentIcons.link_24_regular),
                              label: Text(context.tr('Connect')),
                            ),
                          ),
                          const SizedBox(height: 8),
                          ListenerStatusCard(
                            phase: phase,
                            statusLabel: pairedPeer != null
                                ? context.tr('Completed')
                                : null,
                            statusColor:
                                pairedPeer != null ? Colors.green : null,
                            statusIcon: pairedPeer != null
                                ? FluentIcons.checkmark_circle_24_regular
                                : null,
                            title: context.tr('Pairing'),
                            message: statusMessage,
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (connecting || phase == ListenerPhase.listening)
                      TextButton(
                        onPressed: cancel,
                        child: Text(context.tr('Cancel pairing')),
                      ),
                    if (pairedPeer != null) ...[
                      const SizedBox(height: 16),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          key: const ValueKey('pairing-done'),
                          onPressed: done,
                          child: Text(context.tr('Done')),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
