import 'dart:io';

import 'package:flutter/services.dart';

enum ExternalLaunchFailure { associationMissing, failed }

class ExternalLaunchException implements Exception {
  const ExternalLaunchException(this.kind, this.message);
  final ExternalLaunchFailure kind;
  final String message;
  @override
  String toString() => message;
}

abstract class ExternalMediaLauncher {
  Future<void> open(File file);
}

/// Opens only the staged file path through the Windows shell association.
class WindowsExternalMediaLauncher implements ExternalMediaLauncher {
  const WindowsExternalMediaLauncher();

  static const channel = MethodChannel('elio/external_media');

  @override
  Future<void> open(File file) async {
    try {
      await channel.invokeMethod<void>('open', file.path);
    } on PlatformException catch (error) {
      if (error.code == 'no_association') {
        throw const ExternalLaunchException(
          ExternalLaunchFailure.associationMissing,
          'No application is associated with HEIC/HEIF files.',
        );
      }
      throw ExternalLaunchException(
        ExternalLaunchFailure.failed,
        error.message ?? 'The external application could not be started.',
      );
    } on MissingPluginException catch (error) {
      throw ExternalLaunchException(
        ExternalLaunchFailure.failed,
        error.message ?? 'The external application could not be started.',
      );
    }
  }
}
