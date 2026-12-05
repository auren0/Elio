import '../../l10n/app_localizations.dart';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'dart:io';

import 'package:exif/exif.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../transfers/transfer_screen.dart';

DateTime? parseCaptureDate(String value) {
  final m = RegExp(r'^(\d{4}):(\d{2}):(\d{2}) \d{2}:\d{2}:\d{2}$')
      .firstMatch(value);
  if (m == null) return null;
  final y = int.parse(m[1]!);
  final month = int.parse(m[2]!);
  final day = int.parse(m[3]!);
  final date = DateTime(y, month, day);
  return date.year == y && date.month == month && date.day == day ? date : null;
}

Future<DateTime?> _captureDate(String path) async {
  try {
    final tags = await readExifFromFile(File(path), details: false);
    final value = tags['EXIF DateTimeOriginal']?.printable;
    return value == null ? null : parseCaptureDate(value);
  } catch (_) {
    return null;
  }
}

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key});
  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  final List<(PlatformFile, DateTime?)> items = [];
  bool loading = false;
  Future<void> pick() async {
    setState(() => loading = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.media,
        darwinOptions: const DarwinOptions(
          assetRepresentationMode: DarwinAssetRepresentationMode.current,
          orderedSelection: false,
        ),
      );
      for (final file in files) {
        final path = file.path;
        final date = path == null ? null : await compute(_captureDate, path);
        if (!mounted) return;
        setState(() => items.add((file, date)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tr(
                'Could not open the selected files. Please try again.',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sorted = [...items]
      ..sort((a, b) {
        if (a.$2 == null) return b.$2 == null ? 0 : 1;
        if (b.$2 == null) return -1;
        return b.$2!.compareTo(a.$2!);
      });
    return ListView(
      padding: const EdgeInsets.all(28),
      children: [
        Text(
          context.tr('Selected media'),
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            'Grouped by capture date when it is available in the file. Selection is temporary.',
          ),
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 12,
          children: [
            FilledButton.icon(
              onPressed: loading ? null : pick,
              icon: const Icon(FluentIcons.image_add_24_regular),
              label: Text(
                context.tr(
                  loading ? 'Reading files…' : 'Choose photos and videos',
                ),
              ),
            ),
            if (items.isNotEmpty)
              TextButton(
                onPressed: loading ? null : () => setState(items.clear),
                child: Text(context.tr('Clear')),
              ),
          ],
        ),
        if (loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: LinearProgressIndicator(),
          ),
        if (items.isEmpty && !loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Text(context.tr('No media selected.')),
          ),
        for (var i = 0; i < sorted.length; i++) ...[
          if (i == 0 || sorted[i].$2 != sorted[i - 1].$2)
            Padding(
              padding: const EdgeInsets.only(top: 24, bottom: 8),
              child: Text(
                sorted[i].$2 == null
                    ? context.tr('Date unknown')
                    : MaterialLocalizations.of(context)
                          .formatFullDate(sorted[i].$2!),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: const Icon(FluentIcons.image_24_regular),
            title: Text(sorted[i].$1.name),
            trailing: Wrap(
              children: [
                IconButton(
                  tooltip: context.tr('Send'),
                  icon: const Icon(FluentIcons.send_24_regular),
                  onPressed: loading
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                TransferScreen(selectedFile: sorted[i].$1),
                          ),
                        ),
                ),
                IconButton(
                  tooltip: context.tr('Remove'),
                  icon: const Icon(FluentIcons.dismiss_24_regular),
                  onPressed: loading
                      ? null
                      : () => setState(() => items.remove(sorted[i])),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
