import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/usb/external_media_launcher.dart';
import '../../core/usb/external_media_staging.dart';
import '../../l10n/app_localizations.dart';

enum ExternalHeicOpenResult { opened, cancelled }

class ExternalHeicOpenDialog extends StatefulWidget {
  const ExternalHeicOpenDialog({
    super.key,
    required this.stager,
    required this.launcher,
    required this.fileName,
  });
  final ExternalMediaStager stager;
  final ExternalMediaLauncher launcher;
  final String fileName;

  @override
  State<ExternalHeicOpenDialog> createState() => _ExternalHeicOpenDialogState();
}

class _ExternalHeicOpenDialogState extends State<ExternalHeicOpenDialog> {
  bool _staging = true;
  bool _launching = false;
  bool _cancelled = false;
  int _received = 0;
  int? _total;
  String? _error;
  DateTime _lastProgress = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final stage = await widget.stager.stage(
        onProgress: (received, total) {
          final now = DateTime.now();
          if (!mounted ||
              now.difference(_lastProgress) <
                  const Duration(milliseconds: 100)) {
            return;
          }
          _lastProgress = now;
          setState(() {
            _received = received;
            _total = total;
          });
        },
      );
      if (!mounted || _cancelled) return;
      setState(() {
        _received = _total ?? _received;
        _staging = false;
        _launching = true;
      });
      await widget.launcher.open(stage.file);
      if (mounted) Navigator.of(context).pop(ExternalHeicOpenResult.opened);
    } on ExternalStageException catch (error) {
      if (!mounted) return;
      if (error.kind == ExternalStageFailure.cancelled) return;
      setState(() {
        _staging = false;
        _launching = false;
        _error = _stageMessage(context, error.kind);
      });
    } on ExternalLaunchException catch (error) {
      if (!mounted) return;
      setState(() {
        _staging = false;
        _launching = false;
        _error = context.tr(
          error.kind == ExternalLaunchFailure.associationMissing
              ? 'Windows could not open this HEIC file. Install or select a compatible viewer and make sure the HEIF/HEVC codec is available.'
              : 'The external application could not be started.',
        );
      });
    } catch (error) {
      debugPrint('External HEIC open failed: $error');
      if (!mounted) return;
      setState(() {
        _staging = false;
        _launching = false;
        _error = context.tr('Could not prepare the HEIC file.');
      });
    }
  }

  String _stageMessage(BuildContext context, ExternalStageFailure kind) =>
      context.tr(switch (kind) {
        ExternalStageFailure.cancelled => 'Cancelled.',
        ExternalStageFailure.readFailed => 'The phone could not provide this HEIC file. Check the USB connection and try again.',
        ExternalStageFailure.diskFull =>
          'Not enough free disk space to prepare this HEIC file.',
        ExternalStageFailure.tooLarge =>
          'The HEIC file is larger than the temporary staging limit.',
        ExternalStageFailure.incomplete =>
          'The phone returned an incomplete HEIC file.',
        ExternalStageFailure.stagingFailed =>
          'Could not prepare the HEIC file.',
      });

  void _cancel() {
    _cancelled = true;
    widget.stager.cancel();
    setState(() => _staging = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Navigator.of(context).pop(ExternalHeicOpenResult.cancelled);
      }
    });
  }

  String _formatBytes(int bytes) {
    final units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final formatted = value.toStringAsFixed(unit == 0 ? 0 : 1);
    final localized = AppLocalizations.of(context).locale.languageCode == 'ru'
        ? formatted.replaceAll('.', ',')
        : formatted;
    return '$localized ${units[unit]}';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_staging && !_launching,
      child: AlertDialog(
        title: Text(
          context.tr(
            _error == null
                ? 'Opening HEIC in an external app…'
                : 'Could not open the HEIC file',
          ),
        ),
        content: _error != null
            ? Text(_error!)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: _total != null && _total! > 0
                        ? (_received / _total!).clamp(0.0, 1.0)
                        : null,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr(
                      _staging
                          ? 'Preparing HEIC file…'
                          : 'Opening HEIC in an external app…',
                    ),
                  ),
                  if (_staging)
                    Text(
                      _total == null
                          ? _formatBytes(_received)
                          : '${_formatBytes(_received)} / ${_formatBytes(_total!)}',
                    ),
                ],
              ),
        actions: [
          if (_staging)
            TextButton(onPressed: _cancel, child: Text(context.tr('Cancel')))
          else if (_error != null)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.tr('Close')),
            ),
        ],
      ),
    );
  }
}
