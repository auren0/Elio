import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../core/transfers/companion_transfer_log.dart';
import '../../core/transfers/transfer_formatting.dart';
import '../../l10n/app_localizations.dart';

/// Screen or bottom sheet displaying the detailed transfer log.
class CompanionTransferLogScreen extends StatelessWidget {
  const CompanionTransferLogScreen({
    super.key,
    required this.session,
    this.scrollController,
  });

  final CompanionTransferLogSession session;

  static void show(BuildContext context, CompanionTransferLogSession session) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (_, scrollController) => CompanionTransferLogScreen(
          session: session,
          scrollController: scrollController,
        ),
      ),
    );
  }

  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRu = AppLocalizations.of(context).locale.languageCode == 'ru';
    final totalBytesStr = TransferFormatting.formatBytes(
      session.totalBytes,
      isRussian: isRu,
    );
    final verifiedBytesStr = TransferFormatting.formatBytes(
      session.verifiedBytes,
      isRussian: isRu,
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Transfer details')),
        actions: [
          IconButton(
            icon: const Icon(FluentIcons.dismiss_24_regular),
            tooltip: context.tr('Close'),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(FluentIcons.phone_desktop_24_regular, size: 18, color: theme.colorScheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.trf(
                            'Device: {name}',
                            {'name': session.peerDeviceName},
                          ),
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.trf(
                      'Completed: {completed}/{total} ({verifiedBytes} / {totalBytes})',
                      {
                        'completed': '${session.successfulCount}',
                        'total': '${session.totalFiles}',
                        'verifiedBytes': verifiedBytesStr,
                        'totalBytes': totalBytesStr,
                      },
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (session.failedCount > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      context.trf(
                        'Failed: {count}',
                        {'count': '${session.failedCount}'},
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: session.entries.isEmpty
                  ? Center(
                      child: Text(
                        context.tr('No log entries recorded for this transfer.'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.separated(
                      controller: scrollController,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      itemCount: session.entries.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final entry = session.entries[index];
                        final sizeStr = TransferFormatting.formatBytes(
                          entry.size,
                          isRussian: isRu,
                        );
                        return _buildLogTile(context, entry, sizeStr);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogTile(BuildContext context, CompanionLogEntry entry, String sizeStr) {
    final theme = Theme.of(context);
    final (icon, iconColor, statusLabel) = switch (entry.status) {
      CompanionLogStatus.success => (
        FluentIcons.checkmark_circle_24_regular,
        Colors.green,
        context.tr('Verified copy'),
      ),
      CompanionLogStatus.failed => (
        FluentIcons.error_circle_24_regular,
        theme.colorScheme.error,
        context.tr('Transfer failed'),
      ),
      CompanionLogStatus.cancelled => (
        FluentIcons.dismiss_circle_24_regular,
        theme.colorScheme.error,
        context.tr('Cancelled'),
      ),
      CompanionLogStatus.unattempted => (
        FluentIcons.subtract_circle_24_regular,
        theme.colorScheme.outline,
        context.tr('Not attempted'),
      ),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: iconColor, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '$sizeStr · $statusLabel',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: entry.status == CompanionLogStatus.failed
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (entry.sha256 != null && entry.sha256!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  SelectableText(
                    'SHA-256: ${entry.sha256}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10,
                    ),
                  ),
                ],
                if (entry.error != null && entry.error!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    entry.error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
                if (entry.elapsed != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    TransferFormatting.formatDuration(entry.elapsed!),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
