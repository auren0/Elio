import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../../core/usb/copy_history.dart';
import '../../l10n/app_localizations.dart';

class CopyHistoryDialog extends StatefulWidget {
  const CopyHistoryDialog({super.key, this.store});
  final CopyHistoryStore? store;

  @override
  State<CopyHistoryDialog> createState() => _CopyHistoryDialogState();
}

class _CopyHistoryDialogState extends State<CopyHistoryDialog> {
  late final Future<List<CopyHistoryEntry>> _entries =
      (widget.store ?? CopyHistoryStore()).load();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(context.tr('Copy history')),
      content: SizedBox(
        width: 720,
        height: 440,
        child: FutureBuilder<List<CopyHistoryEntry>>(
          future: _entries,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final entries = (snapshot.data ?? const <CopyHistoryEntry>[])
                .reversed
                .toList(growable: false);
            if (entries.isEmpty) {
              return Center(
                child: Text(context.tr('No copies have been recorded yet.')),
              );
            }
            return ListView.separated(
              itemCount: entries.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final local = entry.copiedAt.toLocal();
                final date = MaterialLocalizations.of(context)
                    .formatMediumDate(local);
                final time = MaterialLocalizations.of(context)
                    .formatTimeOfDay(TimeOfDay.fromDateTime(local));
                return ListTile(
                  leading: Icon(
                    entry.video
                        ? FluentIcons.movies_and_tv_24_regular
                        : FluentIcons.image_24_regular,
                  ),
                  title: Text(
                    entry.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [
                          entry.deviceName ?? context.tr('Unknown device'),
                          if (entry.sourceFolder != null) entry.sourceFolder!,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${context.tr('Destination')}: ${entry.destinationPath}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text('$date · $time'),
                    ],
                  ),
                  trailing: Tooltip(
                    message: [
                      context.tr(
                        entry.verified
                            ? 'Source verified'
                            : 'Copied without source verification',
                      ),
                      if (entry.sourceSha256 != null)
                        'SHA-256: ${entry.sourceSha256}',
                    ].join('\n'),
                    child: Icon(
                      entry.verified
                          ? FluentIcons.checkmark_circle_24_regular
                          : FluentIcons.info_24_regular,
                      color: entry.verified
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Close')),
        ),
      ],
    );
  }
}
