import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'source_deletion_capability.dart';
import 'usb_read_shutdown.dart';
import 'iphone_screenshot_metadata.dart';

class UsbDevice {
  const UsbDevice({
    required this.id,
    required this.name,
    required this.manufacturer,
    this.description = '',
  });
  final String id;
  final String name;
  final String manufacturer;
  final String description;

  /// WPD may return a custom device name, so also recognize Apple's USB VID.
  bool get isAppleMobile {
    final display = '$name $description'.toLowerCase();
    return display.contains('iphone') ||
        display.contains('ipad') ||
        id.toLowerCase().contains('vid_05ac');
  }
}

class UsbFolder {
  const UsbFolder({required this.id, required this.name});
  final String id;
  final String name;
}

Duration? parseUsbDuration(Object? value) =>
    value is int && value > 0 && value <= 9223372036854
    ? Duration(milliseconds: value)
    : null;

String formatUsbDuration(Duration duration) {
  final seconds = duration.inSeconds;
  final hours = seconds ~/ 3600;
  final minutes = (seconds ~/ 60) % 60;
  final remainder = seconds % 60;
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}'
      : '${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}';
}

/// WPD dates without an offset are local wall times; offset dates are instants.
DateTime? parseUsbDate(Object? value) {
  if (value is! String) return null;
  final match = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,6})?(?:Z|[+-]\d{2}:?\d{2})?$',
  ).firstMatch(value);
  if (match == null) return null;
  final parts = List.generate(6, (i) => int.parse(match[i + 1]!));
  final offset = RegExp(r'([+-])(\d{2}):?(\d{2})$').firstMatch(value);
  if (offset != null &&
      (int.parse(offset[2]!) > 23 || int.parse(offset[3]!) > 59)) {
    return null;
  }
  if (parts[0] < 1900 ||
      parts[0] > 2100 ||
      parts[3] > 23 ||
      parts[4] > 59 ||
      parts[5] > 59) {
    return null;
  }
  final date = DateTime.utc(parts[0], parts[1], parts[2]);
  if (date.year != parts[0] || date.month != parts[1] || date.day != parts[2]) {
    return null;
  }
  return DateTime.tryParse(value);
}

class UsbMedia {
  const UsbMedia({
    required this.id,
    required this.name,
    required this.size,
    required this.video,
    this.modified,
    this.created,
    this.authored,
    this.duration,
    this.folders = const [],
    this.persistentId,
    this.captureMetadataScreenshot = false,
    this.captureMetadataChecked = false,
  });
  final String id;
  final String name;
  final int? size;
  final bool video;
  final DateTime? modified;
  final DateTime? created;
  final DateTime? authored;
  final Duration? duration;
  final List<UsbFolder> folders;

  /// Optional WPD PUID; ordinary object IDs are scoped to a device session.
  final String? persistentId;
  final bool captureMetadataScreenshot, captureMetadataChecked;
}

class UsbMediaScanIncomplete implements Exception {
  const UsbMediaScanIncomplete(this.message);
  final String message;
  @override
  String toString() => message;
}

/// States describe the USB-visible catalog, never the phone's physical total.
enum UsbScanState { idle, scanning, complete, incomplete, failed, cancelled }

/// Counts only, with no filenames, device IDs, locations or image contents.
class UsbEnumerationCounts {
  const UsbEnumerationCounts({
    required this.objectsEnumerated,
    required this.objectReferences,
    required this.invalidReferences,
    required this.containers,
    required this.excludedNonMedia,
    required this.unclassified,
    required this.metadataUnavailable,
    required this.unprocessed,
    required this.hiddenMedia,
    this.excludedSidecars,
  });
  factory UsbEnumerationCounts.fromJson(Map<dynamic, dynamic> value) {
    int count(String key) {
      final result = value[key];
      if (result is! int || result < 0) {
        throw FormatException('Invalid scan count: $key');
      }
      return result;
    }

    return UsbEnumerationCounts(
      objectsEnumerated: count('objectsEnumerated'),
      objectReferences: count('objectReferences'),
      invalidReferences: count('invalidReferences'),
      containers: count('containers'),
      excludedNonMedia: count('excludedNonMedia'),
      unclassified: count('unclassified'),
      metadataUnavailable: count('metadataUnavailable'),
      unprocessed: count('unprocessed'),
      hiddenMedia: count('hiddenMedia'),
      excludedSidecars: value['excludedSidecars'] == null
          ? null
          : count('excludedSidecars'),
    );
  }
  final int objectsEnumerated,
      objectReferences,
      invalidReferences,
      containers,
      excludedNonMedia,
      unclassified,
      metadataUnavailable,
      unprocessed,
      hiddenMedia;
  final int? excludedSidecars;
  int get duplicateReferences =>
      objectReferences - objectsEnumerated - invalidReferences;
  bool accountsFor(int media) =>
      duplicateReferences >= 0 &&
      hiddenMedia <= media &&
      (excludedSidecars == null || excludedSidecars! <= excludedNonMedia) &&
      objectsEnumerated ==
          media +
              containers +
              excludedNonMedia +
              unclassified +
              metadataUnavailable +
              unprocessed;
  Map<String, int> toJson() => {
    'objectsEnumerated': objectsEnumerated,
    'objectReferences': objectReferences,
    'duplicateReferences': duplicateReferences,
    'invalidReferences': invalidReferences,
    'containers': containers,
    'excludedNonMedia': excludedNonMedia,
    'excludedSidecars': ?excludedSidecars,
    'unclassified': unclassified,
    'metadataUnavailable': metadataUnavailable,
    'unprocessed': unprocessed,
    'hiddenMedia': hiddenMedia,
  };
}

class UsbScanProgress {
  const UsbScanProgress({
    this.state = UsbScanState.scanning,
    this.foldersVisited = 0,
    this.errors = 0,
    this.lastError,
    this.enumeration,
    this.mediaAccepted = 0,
    this.photosAccepted = 0,
    this.videosAccepted = 0,
    this.duplicateMedia = 0,
    this.captureMetadataChecked = 0,
    this.captureMetadataScreenshots = 0,
    this.skippedServiceFolders = 0,
  });
  final UsbScanState state;
  final int foldersVisited;
  final int errors;
  final String? lastError;
  final UsbEnumerationCounts? enumeration;
  final int mediaAccepted, photosAccepted, videosAccepted, duplicateMedia;
  final int captureMetadataChecked, captureMetadataScreenshots;

  /// Service folders (app-private storage under Android/data, dot-folders)
  /// the phone refused to open. They are not counted as scan errors.
  final int skippedServiceFolders;
}

abstract class UsbMediaScanAware {
  Stream<UsbMedia> scan(
    UsbDevice device, {
    void Function(UsbScanProgress)? onProgress,
  });
}

/// Require a terminal record AND a successful helper exit. Bad optional
/// metadata retains the object and makes incompleteness visible.
Stream<UsbMedia> decodeUsbMediaScan(
  Stream<Map<String, dynamic>> records, {
  void Function(UsbScanProgress)? onProgress,
}) {
  var folders = 0, errors = 0, photos = 0, videos = 0;
  String? lastError;
  var terminal = false, completed = false;
  var duplicateMedia = 0;
  var captureMetadataChecked = 0, captureMetadataScreenshots = 0;
  var skippedService = 0;
  UsbEnumerationCounts? enumeration;
  final ids = <String>{};
  void notify(UsbScanState state) => onProgress?.call(
    UsbScanProgress(
      state: state,
      foldersVisited: folders,
      errors: errors,
      lastError: lastError,
      enumeration: enumeration,
      mediaAccepted: ids.length,
      photosAccepted: photos,
      videosAccepted: videos,
      duplicateMedia: duplicateMedia,
      captureMetadataChecked: captureMetadataChecked,
      captureMetadataScreenshots: captureMetadataScreenshots,
      skippedServiceFolders: skippedService,
    ),
  );
  StreamSubscription<Map<String, dynamic>>? subscription;
  late StreamController<UsbMedia> controller;
  var failed = false;
  void fail(Object error, StackTrace stack) {
    if (failed) return;
    failed = true;
    notify(
      ids.isNotEmpty || terminal
          ? UsbScanState.incomplete
          : UsbScanState.failed,
    );
    controller.addError(error, stack);
    unawaited(controller.close());
  }

  controller = StreamController<UsbMedia>(
    onListen: () {
      notify(UsbScanState.scanning);
      subscription = records.listen(
        (value) {
          if (failed) return;
          try {
            if (terminal) {
              throw const FormatException('Data after scan completion');
            }
            final event = value['event'];
            if (event == 'scanError') {
              errors++;
              lastError =
                  '${value['operation']}: ${value['id']} (0x${(value['code'] as int).toRadixString(16)})';
              notify(UsbScanState.scanning);
              return;
            }
            if (event == 'scanSkipped') {
              skippedService++;
              notify(UsbScanState.scanning);
              return;
            }
            if (event != null) {
              if (!const {
                'scanStarted',
                'scanProgress',
                'scanCompleted',
                'scanIncomplete',
              }.contains(event)) {
                throw const FormatException('Unknown scan response');
              }
              folders = value['foldersVisited'] as int;
              final reportedSkips = value['skippedServiceFolders'];
              if (reportedSkips != null &&
                  (reportedSkips is! int || reportedSkips != skippedService)) {
                throw const FormatException('Skipped folder count mismatch');
              }
              if (value['diagnostics'] != null) {
                enumeration = UsbEnumerationCounts.fromJson(
                  value['diagnostics'] as Map,
                );
              }
              if (event == 'scanCompleted' || event == 'scanIncomplete') {
                terminal = true;
                completed =
                    event == 'scanCompleted' &&
                    errors == 0 &&
                    value['errors'] == 0 &&
                    value['photos'] == photos &&
                    value['videos'] == videos &&
                    (enumeration == null ||
                        (enumeration!.accountsFor(photos + videos) &&
                            enumeration!.unprocessed == 0 &&
                            enumeration!.metadataUnavailable == 0 &&
                            enumeration!.unclassified == 0 &&
                            enumeration!.invalidReferences == 0));
                if (!completed && event == 'scanCompleted') {
                  lastError =
                      'Enumeration and accepted media counts do not reconcile';
                }
              }
              notify(UsbScanState.scanning);
              return;
            }
            final id = value['id'];
            final name = value['name'];
            final video = value['video'];
            if (id is! String ||
                id.isEmpty ||
                name is! String ||
                video is! bool) {
              errors++;
              lastError = 'Invalid media identity';
              notify(UsbScanState.scanning);
              return;
            }
            if (!ids.add(id)) {
              duplicateMedia++;
              return;
            }
            if (value['captureMetadataChecked'] == true) {
              captureMetadataChecked++;
            }
            if (value['captureMetadataScreenshot'] == true) {
              captureMetadataScreenshots++;
            }
            final ancestors = <UsbFolder>[];
            final rawFolders = value['folders'];
            if (rawFolders != null && rawFolders is! List) {
              errors++;
              lastError = 'Invalid folder metadata';
            } else {
              for (final entry in (rawFolders as List?) ?? const []) {
                if (entry is Map &&
                    entry['id'] is String &&
                    entry['name'] is String) {
                  ancestors.add(
                    UsbFolder(
                      id: entry['id'] as String,
                      name: entry['name'] as String,
                    ),
                  );
                } else {
                  errors++;
                  lastError = 'Invalid folder metadata';
                }
              }
            }
            if (video) {
              videos++;
            } else {
              photos++;
            }
            controller.add(
              UsbMedia(
                id: id,
                name: name,
                size: value['size'] is int && (value['size'] as int) >= 0
                    ? value['size'] as int
                    : null,
                video: video,
                modified: parseUsbDate(value['modified']),
                created: parseUsbDate(value['created']),
                authored: parseUsbDate(value['authored']),
                duration: parseUsbDuration(value['durationMs']),
                persistentId: value['persistentId'] is String
                    ? value['persistentId'] as String
                    : null,
                folders: ancestors,
                captureMetadataScreenshot:
                    value['captureMetadataScreenshot'] == true,
                captureMetadataChecked: value['captureMetadataChecked'] == true,
              ),
            );
          } catch (error, stack) {
            fail(error, stack);
          }
        },
        onError: fail,
        onDone: () {
          if (!failed) {
            if (!terminal || !completed) {
              fail(
                const UsbMediaScanIncomplete(
                  'Enumeration did not confirm a complete catalog.',
                ),
                StackTrace.current,
              );
            } else {
              notify(UsbScanState.complete);
            }
          }
          unawaited(controller.close());
        },
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () => subscription?.cancel(),
  );
  return controller.stream;
}

class UsbThumbnailUnavailable implements Exception {
  const UsbThumbnailUnavailable();
}

abstract class UsbMediaProvider {
  Future<List<UsbDevice>> devices();
  Stream<UsbMedia> media(UsbDevice device);
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item);
  Stream<List<int>> original(UsbDevice device, UsbMedia item);
}

/// Uses the Windows Portable Devices API in a separate process so slow or
/// disconnected device drivers cannot block Flutter's UI thread.
class WindowsUsbMediaProvider
    implements
        UsbMediaProvider,
        UsbSourceDeletionAware,
        UsbMediaScanAware,
        UsbSourceInspectionAware,
        UsbReadRecoveryAware {
  WindowsUsbMediaProvider({String? executable})
    : executable =
          executable ??
          '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}elio_wpd.exe';
  final String executable;
  @override
  UsbReadCleanup? lastReadCleanup;
  bool _readHelperUnresponsive = false;
  final _readShutdowns = <Future<void>>{};

  Stream<List<int>> _run(List<String> arguments) {
    Process? process;
    Future<Process>? startup;
    StreamSubscription<List<int>>? output;
    var cancelled = false;
    late StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () async {
        try {
          if (_readShutdowns.isNotEmpty) {
            await Future.wait(_readShutdowns.toList());
          }
          if (cancelled) return;
          if (_readHelperUnresponsive && arguments.first != 'devices') {
            throw const FileSystemException(
              'USB cleanup has not finished. Reconnect the phone before retrying.',
            );
          }
          startup = Process.start(executable, arguments, runInShell: false);
          final started = await startup!;
          process = started;
          if (cancelled) {
            started.kill();
            return;
          }
          final errors = started.stderr.transform(utf8.decoder).join();
          output = started.stdout.listen(
            (bytes) {
              if (!cancelled) controller.add(bytes);
            },
            onError: (Object error, StackTrace stack) {
              if (!cancelled) controller.addError(error, stack);
            },
            onDone: () async {
              final code = await started.exitCode;
              final message = await errors;
              if (!cancelled && code != 0) {
                final description = message.trim().isEmpty
                    ? 'Could not access the phone.'
                    : message.trim();
                controller.addError(
                  code == 2 && arguments.first == 'media'
                      ? UsbMediaScanIncomplete(description)
                      : code == 3 && arguments.first == 'thumbnail'
                      ? const UsbThumbnailUnavailable()
                      : FileSystemException(description),
                );
              }
              if (!cancelled) await controller.close();
            },
          );
        } catch (error, stack) {
          if (!cancelled) {
            controller.addError(error, stack);
            await controller.close();
          }
        }
      },
      onPause: () => output?.pause(),
      onResume: () => output?.resume(),
      onCancel: () {
        cancelled = true;
        final cleanup = () async {
          // Do not start another device scan/copy until this helper has exited,
          // including cancellation while Process.start is still pending.
          try {
            final started = process ?? await startup;
            if (started != null) {
              if (arguments.first == 'read') {
                // Keep draining stdout while the resource-owning helper closes
                // its WPD stream. Terminating mid-read can leave iPhone access
                // failing after cancellation. Bound a stalled driver's shutdown.
                output?.resume();
                lastReadCleanup = await stopUsbRead(
                  exitCode: started.exitCode,
                  signal: () async {
                    started.stdin.write('c');
                    await started.stdin.flush();
                  },
                  terminate: () {
                    started.kill();
                  },
                );
                if (lastReadCleanup == UsbReadCleanup.unresponsive) {
                  _readHelperUnresponsive = true;
                  unawaited(
                    started.exitCode.then((_) {
                      _readHelperUnresponsive = false;
                    }),
                  );
                }
              } else {
                started.kill();
                await started.exitCode.timeout(const Duration(seconds: 1));
              }
            }
          } catch (_) {
            // A failed process start has no helper to terminate.
          }
          await output?.cancel();
        }();
        if (arguments.first == 'read') {
          _readShutdowns.add(cleanup);
          unawaited(
            cleanup.then(
              (_) {
                _readShutdowns.remove(cleanup);
              },
              onError: (Object _, StackTrace _) {
                _readShutdowns.remove(cleanup);
              },
            ),
          );
        }
        return cleanup;
      },
    );
    return controller.stream;
  }

  Stream<Map<String, dynamic>> _jsonLines(List<String> args) =>
      _run(args)
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .map((line) {
            final value = jsonDecode(line);
            if (value is! Map<String, dynamic>) {
              throw const FormatException('Invalid device response');
            }
            return value;
          });

  @override
  Future<List<UsbDevice>> devices() async =>
      await _jsonLines(['devices'])
          .timeout(const Duration(seconds: 20))
          .map(
            (value) => UsbDevice(
              id: value['id'] as String,
              name: value['name'] as String,
              manufacturer: value['manufacturer'] as String,
              description: value['description'] as String? ?? '',
            ),
          )
          .toList();

  @override
  Stream<UsbMedia> media(UsbDevice device) => scan(device);

  @override
  Stream<UsbMedia> scan(
    UsbDevice device, {
    void Function(UsbScanProgress)? onProgress,
  }) {
    final native = _jsonLines(['media', device.id])
        .timeout(const Duration(minutes: 1));
    return decodeUsbMediaScan(
      device.isAppleMobile
          ? enrichAppleScreenshotRecords(
              native,
              (row) => _jsonLines([
                'png-metadata',
                device.id,
                row['id'] as String,
                row['persistentId'] as String,
              ]).timeout(const Duration(seconds: 15)),
            )
          : native,
      onProgress: onProgress,
    );
  }

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async {
    try {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in _run([
        'thumbnail',
        device.id,
        item.id,
        item.video ? 'video' : 'image',
        if (item.persistentId?.isNotEmpty ?? false) item.persistentId!,
      ]).timeout(const Duration(seconds: 15))) {
        bytes.add(chunk);
      }
      final result = bytes.takeBytes();
      return result.isEmpty ? null : result;
    } on UsbThumbnailUnavailable {
      return null;
    }
  }

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) => _run([
    'read',
    device.id,
    item.id,
    if (item.persistentId?.isNotEmpty ?? false) item.persistentId!,
  ]);

  @override
  Future<SourceDeletionCapability> sourceDeletionCapability(
    UsbDevice device,
  ) async {
    try {
      final values = await _jsonLines(['capabilities', device.id])
          .timeout(const Duration(seconds: 15))
          .toList();
      if (values.isEmpty) return SourceDeletionCapability.unverified;
      return parseSourceDeletionCapability(values.first['deleteObjects']);
    } catch (_) {
      return SourceDeletionCapability.unverified;
    }
  }

  @override
  Future<UsbSourceInspection> inspectSourceCapability(
    UsbDevice device,
    UsbMedia item,
  ) async {
    if (item.persistentId?.isNotEmpty != true) {
      return UsbSourceInspection(
        error: StateError('Persistent source identity unavailable'),
      );
    }
    try {
      final rows = await _jsonLines([
        'inspect',
        device.id,
        item.id,
        item.persistentId!,
      ]).timeout(const Duration(seconds: 15)).toList();
      if (rows.length != 1) {
        throw const FormatException('Invalid source inspection response');
      }
      return UsbSourceInspection.fromJson(rows.single, item);
    } catch (error) {
      return UsbSourceInspection(error: error);
    }
  }
}
