import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../core/transfers/companion_batch_manifest.dart';
import '../../core/transfers/transfer_formatting.dart';
import '../../l10n/app_localizations.dart';

/// Desktop dialog for secure batch approval.
/// Shows:
/// - Authenticated paired device name
/// - Total file count
/// - Total byte size
/// - Destination folder
/// - Scrollable list / preview of filenames and sizes
/// - Accept all and Reject all actions
class CompanionBatchApprovalDialog extends StatefulWidget {
  const CompanionBatchApprovalDialog({
    super.key,
    required this.manifest,
    required this.destinationPath,
    required this.peerDeviceName,
  });

  final CompanionBatchManifest manifest;
  final String destinationPath;
  final String peerDeviceName;

  @override
  State<CompanionBatchApprovalDialog> createState() =>
      _CompanionBatchApprovalDialogState();
}

class _CompanionBatchApprovalDialogState
    extends State<CompanionBatchApprovalDialog> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRu = AppLocalizations.of(context).locale.languageCode == 'ru';
    final totalBytesStr = TransferFormatting.formatBytes(
      widget.manifest.totalBytes,
      isRussian: isRu,
    );

    return AlertDialog(
      title: Row(
        children: [
          Icon(FluentIcons.folder_open_24_regular, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              context.tr('Accept batch of Android originals?'),
              style: theme.textTheme.titleLarge,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _infoRow(
                      context,
                      label: context.tr('Device: {name}'),
                      labelArgs: {'name': widget.peerDeviceName},
                      icon: FluentIcons.phone_24_regular,
                    ),
                    const SizedBox(height: 6),
                    _infoRow(
                      context,
                      label: context.trf(
                        'Total: {count} file(s), {size}',
                        {
                          'count': '${widget.manifest.totalFiles}',
                          'size': totalBytesStr,
                        },
                      ),
                      icon: FluentIcons.folder_24_regular,
                    ),
                    const SizedBox(height: 6),
                    _infoRow(
                      context,
                      label: context.trf(
                        'Destination: {path}',
                        {'path': widget.destinationPath},
                      ),
                      icon: FluentIcons.folder_open_24_regular,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    context.tr('Manifest items:'),
                    style: theme.textTheme.titleSmall,
                  ),
                  TextButton.icon(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    icon: Icon(
                      _expanded ? FluentIcons.chevron_up_24_regular : FluentIcons.chevron_down_24_regular,
                      size: 18,
                    ),
                    label: Text(
                      _expanded
                          ? context.tr('Collapse list')
                          : context.tr('Expand list'),
                    ),
                  ),
                ],
              ),
              if (_expanded)
                Container(
                  constraints: const BoxConstraints(maxHeight: 220),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: widget.manifest.items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = widget.manifest.items[index];
                      final sizeStr = TransferFormatting.formatBytes(
                        item.size,
                        isRussian: isRu,
                      );
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          item.mimeType.startsWith('video/')
                              ? FluentIcons.movies_and_tv_24_regular
                              : FluentIcons.image_24_regular,
                          size: 20,
                        ),
                        title: Text(
                          item.name,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                        subtitle: Text(
                          sizeStr,
                          style: theme.textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('batch-dialog-reject'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.tr('Reject all')),
        ),
        FilledButton(
          key: const ValueKey('batch-dialog-accept'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.tr('Accept all')),
        ),
      ],
    );
  }

  Widget _infoRow(
    BuildContext context, {
    required String label,
    Map<String, String>? labelArgs,
    required IconData icon,
  }) {
    final theme = Theme.of(context);
    final text = labelArgs != null ? context.trf(label, labelArgs) : label;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
