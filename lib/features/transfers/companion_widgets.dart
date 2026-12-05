import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/transfers/companion_receiver.dart';
import '../../core/transfers/network_addresses.dart';
import '../../l10n/app_localizations.dart';

class CompanionSection extends StatelessWidget {
  const CompanionSection({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );
}

class ListenerStatusCard extends StatelessWidget {
  const ListenerStatusCard({
    super.key,
    required this.phase,
    required this.title,
    this.address,
    this.port,
    this.message,
    this.statusLabel,
    this.statusColor,
    this.statusIcon,
  });

  final ListenerPhase phase;
  final String title;
  final String? address;
  final int? port;
  final String? message;
  final String? statusLabel;
  final Color? statusColor;
  final IconData? statusIcon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final defaultStatus = switch (phase) {
      ListenerPhase.stopped => (
        FluentIcons.record_stop_24_regular,
        colors.onSurfaceVariant,
        context.tr('Stopped'),
      ),
      ListenerPhase.starting => (
        FluentIcons.timer_24_regular,
        colors.primary,
        context.tr('Starting'),
      ),
      ListenerPhase.listening => (
        FluentIcons.checkmark_circle_24_regular,
        Colors.green,
        context.tr('Listening'),
      ),
      ListenerPhase.stopping => (
        FluentIcons.timer_24_regular,
        colors.primary,
        context.tr('Stopping'),
      ),
      ListenerPhase.failed => (
        FluentIcons.error_circle_24_regular,
        colors.error,
        context.tr('Failed state'),
      ),
    };
    final icon = statusIcon ?? defaultStatus.$1;
    final color = statusColor ?? defaultStatus.$2;
    final label = statusLabel ?? defaultStatus.$3;
    final endpoint = address == null || port == null ? null : '$address:$port';
    return Semantics(
      liveRegion: true,
      label: '$title: $label${endpoint == null ? '' : ' $endpoint'}',
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: .45)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$title: $label',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  if (endpoint != null)
                    SelectableText(
                      endpoint,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(fontFamily: 'JetBrainsMono'),
                    ),
                  if (message != null && message!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        message!,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class FingerprintCard extends StatelessWidget {
  const FingerprintCard({
    super.key,
    required this.title,
    required this.fingerprint,
    this.message,
  });

  final String title;
  final String? fingerprint;
  final String? message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleSmall),
            ),
            IconButton(
              key: const ValueKey('copy-fingerprint'),
              tooltip: context.tr('Copy fingerprint'),
              onPressed: fingerprint == null
                  ? null
                  : () async {
                      await Clipboard.setData(
                        ClipboardData(text: fingerprint!),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(context.tr('Fingerprint copied.')),
                          ),
                        );
                      }
                    },
              icon: const Icon(FluentIcons.copy_24_regular),
            ),
          ],
        ),
        SelectableText(
          fingerprint ?? '—',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontFamily: 'JetBrainsMono'),
        ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(message!, style: Theme.of(context).textTheme.bodySmall),
          ),
      ],
    ),
  );
}

class NetworkAddressSelector extends StatelessWidget {
  const NetworkAddressSelector({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    required this.onRefresh,
    this.enabled = true,
  });

  final List<NetworkAddressOption> options;
  final NetworkAddressOption? selected;
  final ValueChanged<NetworkAddressOption?> onChanged;
  final VoidCallback onRefresh;
  final bool enabled;

  String _label(BuildContext context, NetworkAddressOption option) {
    final kind = option.isVirtual
        ? context.tr('VPN or virtual interface')
        : option.isPrivate
        ? context.tr('Home LAN address')
        : context.tr('Network address');
    final name = option.interfaceName.isEmpty
        ? option.address
        : '${option.interfaceName} · ${option.address}';
    return '$name · $kind';
  }

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.tr(
              'No local IPv4 address was found. Connect to the local network and refresh.',
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: enabled ? onRefresh : null,
            icon: const Icon(FluentIcons.arrow_clockwise_24_regular),
            label: Text(context.tr('Refresh addresses')),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: DropdownButtonFormField<NetworkAddressOption>(
                key: const ValueKey('network-address-selector'),
                initialValue: selected,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: context.tr('Desktop network address'),
                  border: const OutlineInputBorder(),
                ),
                items: [
                  for (final option in options)
                    DropdownMenuItem(
                      value: option,
                      child: Text(
                        _label(context, option),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: enabled ? onChanged : null,
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              key: const ValueKey('refresh-addresses'),
              tooltip: context.tr('Refresh addresses'),
              onPressed: enabled ? onRefresh : null,
              icon: const Icon(FluentIcons.arrow_clockwise_24_regular),
            ),
          ],
        ),
        if (selected != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    selected!.address,
                    key: const ValueKey('selected-network-address'),
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(fontFamily: 'JetBrainsMono'),
                  ),
                ),
                IconButton(
                  key: const ValueKey('copy-network-address'),
                  tooltip: context.tr('Copy address'),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: selected!.address),
                    );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(context.tr('Address copied.'))),
                      );
                    }
                  },
                  icon: const Icon(FluentIcons.copy_24_regular),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
