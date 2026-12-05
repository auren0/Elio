import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';

enum ConnectionPlatform { android, iphone }

class ConnectionAssistant extends StatefulWidget {
  const ConnectionAssistant({
    super.key,
    required this.status,
    required this.discovering,
    required this.onRefresh,
    this.error,
    this.deviceChoices = const [],
  });

  final String status;
  final bool discovering;
  final VoidCallback onRefresh;
  final String? error;
  final List<Widget> deviceChoices;

  @override
  State<ConnectionAssistant> createState() => _ConnectionAssistantState();
}

class _ConnectionAssistantState extends State<ConnectionAssistant> {
  ConnectionPlatform platform = ConnectionPlatform.android;

  List<String> get _instructions => switch (platform) {
    ConnectionPlatform.android => const [
      'Connect your phone to the computer using USB.',
      'Unlock your phone.',
      'Open the USB settings on your phone.',
      'Select File transfer.',
    ],
    ConnectionPlatform.iphone => const [
      'Connect your iPhone to the computer using USB.',
      'Unlock your iPhone.',
      'If prompted, tap Trust or allow photo access.',
      'Wait for your iPhone to appear in Elio.',
    ],
  };

  String get _note => switch (platform) {
    ConnectionPlatform.android => 'The USB mode is selected on the phone itself. Elio cannot switch Android to file transfer automatically.',
    ConnectionPlatform.iphone =>
      'The exact prompt depends on the iPhone and iOS version.',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const ValueKey('connection-assistant'),
      color: colors.surfaceContainerHighest.withValues(alpha: .35),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(FluentIcons.usb_plug_24_regular, color: colors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('Connect your phone with a USB cable'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  if (widget.discovering)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                widget.status,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (widget.error != null) ...[
                const SizedBox(height: 6),
                Text(
                  context.tr(widget.error!),
                  style: TextStyle(color: colors.error),
                ),
              ],
              if (widget.deviceChoices.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  context.tr('Choose a connected device'),
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                ...widget.deviceChoices,
              ],
              const SizedBox(height: 14),
              SegmentedButton<ConnectionPlatform>(
                segments: const [
                  ButtonSegment(
                    value: ConnectionPlatform.android,
                    icon: Icon(FluentIcons.phone_24_regular),
                    label: Text('Android'),
                  ),
                  ButtonSegment(
                    value: ConnectionPlatform.iphone,
                    icon: Icon(FluentIcons.phone_24_regular),
                    label: Text('iPhone'),
                  ),
                ],
                selected: {platform},
                onSelectionChanged: (value) =>
                    setState(() => platform = value.first),
              ),
              const SizedBox(height: 14),
              for (var i = 0; i < _instructions.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '${i + 1}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr(_instructions[i]),
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              Text(
                context.tr(_note),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                context.tr(
                  'If Windows cannot find the iPhone, install the Apple Devices app and reconnect it.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: widget.discovering ? null : widget.onRefresh,
                  icon: const Icon(
                    FluentIcons.arrow_clockwise_24_regular,
                    size: 18,
                  ),
                  label: Text(context.tr('Refresh devices')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
