import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../core/transfers/companion_transfer_log.dart';
import '../../core/transfers/transfer_formatting.dart';
import '../../l10n/app_localizations.dart';

/// Dedicated screen for Windows and Android transfer history.
/// Groups transfers by batch/session with lazy rendering for scalability.
class CompanionTransferHistoryScreen extends StatelessWidget {
  const CompanionTransferHistoryScreen({super.key});

  static Future<void> push(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const CompanionTransferHistoryScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRu = AppLocalizations.of(context).locale.languageCode == 'ru';

    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Transfer history')),
        actions: [
          IconButton(
            key: const ValueKey('clear-history-button'),
            icon: const Icon(FluentIcons.delete_24_regular),
            tooltip: context.tr('Clear history'),
            onPressed: () => _confirmClearHistory(context),
          ),
        ],
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: CompanionTransferLogStore.instance,
          builder: (context, _) {
            final sessions = CompanionTransferLogStore.instance.sessions.reversed.toList();

            return Column(
              children: [
                // Session retention banner
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        FluentIcons.info_24_regular,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          context.tr('History is retained for the current application session.'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Sessions List or Empty State
                Expanded(
                  child: sessions.isEmpty
                      ? _buildEmptyState(context)
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          itemCount: sessions.length,
                          itemBuilder: (context, index) {
                            final session = sessions[index];
                            return _BatchSessionCard(
                              key: ValueKey('history-session-${session.sessionId}-$index'),
                              session: session,
                              isRu: isRu,
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              FluentIcons.history_24_regular,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              context.tr('No transfer history yet.'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr('Completed transfers will appear here.'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(context.tr('Clear transfer history?')),
            content: Text(
              context.tr('All recorded transfer logs for this session will be cleared.'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(context.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(context.tr('Clear')),
              ),
            ],
          ),
        ) ??
        false;

    if (confirmed) {
      CompanionTransferLogStore.instance.clear();
    }
  }
}

class _BatchSessionCard extends StatelessWidget {
  const _BatchSessionCard({
    super.key,
    required this.session,
    required this.isRu,
  });

  final CompanionTransferLogSession session;
  final bool isRu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalBytesStr = TransferFormatting.formatBytes(
      session.totalBytes,
      isRussian: isRu,
    );
    final verifiedBytesStr = TransferFormatting.formatBytes(
      session.verifiedBytes,
      isRussian: isRu,
    );

    final isFailed = session.failedCount > 0;
    final isCancelled = session.cancelledCount > 0;
    final isSuccess = !isFailed && !isCancelled && session.successfulCount > 0;

    final statusIcon = isSuccess
        ? FluentIcons.checkmark_circle_24_regular
        : (isFailed
            ? FluentIcons.error_circle_24_regular
            : (isCancelled
                ? FluentIcons.dismiss_circle_24_regular
                : FluentIcons.timer_24_regular));

    final statusColor = isSuccess
        ? Colors.green
        : (isFailed
            ? theme.colorScheme.error
            : (isCancelled
                ? theme.colorScheme.error
                : theme.colorScheme.primary));

    final statusText = isSuccess
        ? context.tr('Completed')
        : (isFailed
            ? context.tr('Transfer failed')
            : (isCancelled
                ? context.tr('Cancelled')
                : context.tr('Transferring…')));

    final directionLabel = session.isReceiver
        ? context.tr('Received')
        : context.tr('Sent');

    final dateStr = MaterialLocalizations.of(context)
        .formatMediumDate(session.startedAt.toLocal());
    final timeStr = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(session.startedAt.toLocal()));
    final durationStr = TransferFormatting.formatDuration(session.duration);

    return Card(
      elevation: 1,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Icon(
          FluentIcons.phone_desktop_24_regular,
          color: theme.colorScheme.primary,
          size: 28,
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                session.peerDeviceName,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                directionLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(statusIcon, size: 16, color: statusColor),
                  const SizedBox(width: 6),
                  Text(
                    statusText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: statusColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '$dateStr · $timeStr ($durationStr)',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${session.successfulCount} / ${session.totalFiles} ${context.tr('files')} · $verifiedBytesStr / $totalBytesStr',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        children: [
          if (session.entries.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text(
                context.tr('No individual file details recorded for this session.'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: session.entries.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, fileIndex) {
                final entry = session.entries[fileIndex];
                final sizeStr = TransferFormatting.formatBytes(
                  entry.size,
                  isRussian: isRu,
                );
                return _buildFileItemTile(context, entry, sizeStr);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildFileItemTile(
    BuildContext context,
    CompanionLogEntry entry,
    String sizeStr,
  ) {
    final theme = Theme.of(context);
    final (fileIcon, fileIconColor, fileStatusLabel) = switch (entry.status) {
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
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(fileIcon, color: fileIconColor, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$sizeStr · $fileStatusLabel',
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
