import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../core/transfers/companion_transfer_tracker.dart';
import '../../core/transfers/transfer_formatting.dart';
import '../../l10n/app_localizations.dart';

/// Card showing real live transfer progress, current file, speeds, elapsed time and ETA.
class CompanionTransferProgressCard extends StatelessWidget {
  const CompanionTransferProgressCard({
    super.key,
    required this.tracker,
    this.onCancel,
    this.onViewDetails,
  });

  final CompanionTransferTracker tracker;
  final VoidCallback? onCancel;
  final VoidCallback? onViewDetails;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: tracker,
      builder: (context, _) {
        final report = tracker.report();
        final theme = Theme.of(context);
        final isRu = AppLocalizations.of(context).locale.languageCode == 'ru';

        final totalBytesStr = TransferFormatting.formatBytes(
          report.totalBytes,
          isRussian: isRu,
        );
        final transferredBytesStr = TransferFormatting.formatBytes(
          report.transferredBytes,
          isRussian: isRu,
        );
        final speedStr = TransferFormatting.formatSpeed(
          report.speedBytesPerSecond,
          isRussian: isRu,
        );
        final etaStr = TransferFormatting.formatEta(
          report.estimatedRemaining,
          isRussian: isRu,
        );
        final elapsedStr = TransferFormatting.formatDuration(report.elapsed);

        final stateLabel = switch (report.state) {
          CompanionTransferState.preparing => context.tr('Preparing transfer…'),
          CompanionTransferState.awaitingApproval =>
            context.tr('Awaiting desktop approval…'),
          CompanionTransferState.transferring =>
            report.totalFiles > 1
                ? context.trf(
                    'Transferring file {current} of {total}…',
                    {
                      'current': '${report.completedFiles + 1}',
                      'total': '${report.totalFiles}',
                    },
                  )
                : context.tr('Transferring…'),
          CompanionTransferState.verifying => context.tr('Verifying SHA-256…'),
          CompanionTransferState.completed => context.tr('Transfer completed'),
          CompanionTransferState.failed => context.tr('Transfer failed'),
          CompanionTransferState.cancelled => context.tr('Transfer cancelled'),
        };

        final isActive = report.state == CompanionTransferState.preparing ||
            report.state == CompanionTransferState.awaitingApproval ||
            report.state == CompanionTransferState.transferring ||
            report.state == CompanionTransferState.verifying;

        return Card(
          elevation: 2,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        stateLabel,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (report.state == CompanionTransferState.transferring ||
                        report.state == CompanionTransferState.completed)
                      Text(
                        '${(report.overallProgress * 100).toStringAsFixed(0)}%',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: report.state == CompanionTransferState.preparing ||
                          report.state == CompanionTransferState.awaitingApproval
                      ? null
                      : report.overallProgress,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  runSpacing: 4,
                  children: [
                    Text(
                      '$transferredBytesStr / $totalBytesStr',
                      style: theme.textTheme.bodyMedium,
                    ),
                    Text(
                      '${report.completedFiles} / ${report.totalFiles} ${context.tr('files')}',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
                if (report.currentFileName != null &&
                    report.state == CompanionTransferState.transferring) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          report.currentFileName!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (report.currentFileProgress != null) ...[
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: report.currentFileProgress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${TransferFormatting.formatBytes(report.currentFileBytes, isRussian: isRu)} / ${TransferFormatting.formatBytes(report.currentFileTotal, isRussian: isRu)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 10,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: [
                    _metric(
                      context,
                      label: context.tr('Speed'),
                      value: speedStr,
                    ),
                    _metric(
                      context,
                      label: context.tr('Elapsed'),
                      value: elapsedStr,
                    ),
                    if (isActive && report.state == CompanionTransferState.transferring)
                      _metric(
                        context,
                        label: context.tr('Remaining'),
                        value: etaStr,
                      ),
                  ],
                ),
                if (report.errorMessage != null &&
                    report.errorMessage!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    report.errorMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (onViewDetails != null)
                      TextButton.icon(
                        key: const ValueKey('transfer-view-details-btn'),
                        onPressed: onViewDetails,
                        icon: const Icon(FluentIcons.text_bullet_list_ltr_24_regular, size: 18),
                        label: Text(context.tr('View details')),
                      ),
                    if (isActive && onCancel != null)
                      OutlinedButton(
                        key: const ValueKey('transfer-cancel-btn'),
                        onPressed: onCancel,
                        child: Text(context.tr('Cancel transfer')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _metric(BuildContext context, {required String label, required String value}) {
    final theme = Theme.of(context);
    return Text.rich(
      TextSpan(
        text: '$label: ',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
        children: [
          TextSpan(
            text: value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
