import 'dart:typed_data';
import 'dart:async';

import 'package:exif/exif.dart';

/// Positive evidence requires two explicit capture tags and no conflicting
/// optical-camera tags. Dimensions, format, OS version and missing EXIF alone
/// never identify a screenshot. This is not PhotoKit album membership.
bool hasApplePngScreenshotTags(Map<String, IfdTag> tags) {
  String text(String key) =>
      tags[key]?.printable.replaceAll('\u0000', '').trim().toLowerCase() ?? '';
  return text('EXIF UserComment') == 'screenshot' &&
      text('Image ImageDescription') == 'screenshot' &&
      !const [
        'Image Model',
        'EXIF LensModel',
        'EXIF ExposureTime',
        'EXIF FNumber',
        'EXIF FocalLength',
        'EXIF ISOSpeedRatings',
      ].any(tags.containsKey);
}

/// Bound offsets/counts and reject cycles before calling the existing EXIF
/// decoder. Vendor MakerNotes are unnecessary for this capture-tag check.
bool isBoundedCaptureTiff(Uint8List bytes) {
  if (bytes.length < 8 || bytes.length > 64 * 1024) return false;
  final data = ByteData.sublistView(bytes);
  final endian = bytes[0] == 73 && bytes[1] == 73 ? Endian.little : Endian.big;
  if (endian == Endian.big && (bytes[0] != 77 || bytes[1] != 77)) return false;
  if (data.getUint16(2, endian) != 42) return false;
  final pending = [data.getUint32(4, endian)], visited = <int>{};
  var decodedBytes = 0;
  const widths = {
    1: 1,
    2: 1,
    3: 2,
    4: 4,
    5: 8,
    6: 1,
    7: 1,
    8: 2,
    9: 4,
    10: 8,
    11: 4,
    12: 8,
    13: 4,
  };
  while (pending.isNotEmpty) {
    final offset = pending.removeLast();
    if (offset == 0) continue;
    if (offset < 8 ||
        offset + 2 > bytes.length ||
        visited.length >= 32 ||
        !visited.add(offset)) {
      return false;
    }
    final count = data.getUint16(offset, endian);
    if (count > 256 || offset + 2 + count * 12 + 4 > bytes.length) return false;
    for (var i = 0; i < count; i++) {
      final entry = offset + 2 + i * 12,
          tag = data.getUint16(entry, endian),
          type = data.getUint16(entry + 2, endian);
      final width = widths[type];
      if (width == null || tag == 0x927c) return false;
      final length = data.getUint32(entry + 4, endian), total = length * width;
      decodedBytes += total;
      if (decodedBytes > 256 * 1024) return false;
      final value = total > 4 ? data.getUint32(entry + 8, endian) : entry + 8;
      if (total > bytes.length || value + total > bytes.length) return false;
      if (const {0x8769, 0x8825, 0xa005, 0x014a}.contains(tag)) {
        if ((type != 4 && type != 13) || length > 32) return false;
        for (var child = 0; child < length; child++) {
          pending.add(data.getUint32(value + child * 4, endian));
        }
      }
    }
    pending.add(data.getUint32(offset + 2 + count * 12, endian));
  }
  return true;
}

/// Decode only the bounded TIFF metadata extracted before PNG image pixels.
/// Optional metadata failures must never remove an enumerated media item.
Future<Map<String, dynamic>> enrichAppleScreenshotMetadata(
  Map<String, dynamic> row,
) async {
  final clean = Map<String, dynamic>.of(row)..remove('pngExifHex');
  clean['captureMetadataScreenshot'] = false;
  clean['captureMetadataChecked'] = false;
  if (row['event'] != null ||
      row['pngMetadataChecked'] != true ||
      row['video'] != false) {
    return clean;
  }
  final hex = row['pngExifHex'];
  if (hex == '') {
    clean['captureMetadataChecked'] = true;
    return clean;
  }
  if (hex is! String ||
      hex.length > 128 * 1024 ||
      hex.length.isOdd ||
      !RegExp(r'^[a-fA-F0-9]+$').hasMatch(hex)) {
    return clean;
  }
  try {
    final bytes = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    if (!isBoundedCaptureTiff(bytes)) return clean;
    // The dependency's quick mode deliberately skips UserComment.
    final tags = await readExifFromBytes(bytes, strict: true);
    clean['captureMetadataChecked'] = tags.isNotEmpty;
    clean['captureMetadataScreenshot'] = hasApplePngScreenshotTags(tags);
  } catch (_) {
    /* An unreadable optional marker leaves the photo unclassified. */
  }
  return clean;
}

/// Metadata probes are latency-bound on iPhone: measured on a real device,
/// 15 probes took 1.87 s one at a time, 0.69 s with 2, 0.48 s with 3 and
/// 0.41 s with 4, with no failures.
const applePngProbeParallelism = 4;

/// Runs [handle] for up to [limit] items at once but emits results in input
/// order, so the output stays deterministic and still streams. Cancelling the
/// result cancels every running [handle] stream (and so its helper process).
Stream<T> _inOrderParallel<I, T>(
  List<I> items,
  Stream<T> Function(I item) handle,
  int limit,
) {
  final subscriptions = <int, StreamSubscription<T>>{};
  final buffers = <int, List<T>>{};
  final finished = <int>{};
  var next = 0, emitted = 0;
  var stopped = false;
  late StreamController<T> controller;

  Future<void> stop() async {
    stopped = true;
    final running = subscriptions.values.toList();
    subscriptions.clear();
    await Future.wait(running.map((s) => s.cancel()));
  }

  void flush() {
    while (emitted < items.length && finished.contains(emitted)) {
      for (final value in buffers.remove(emitted) ?? const []) {
        controller.add(value);
      }
      emitted++;
    }
    if (emitted == items.length && !controller.isClosed) controller.close();
  }

  void fill() {
    while (!stopped && subscriptions.length < limit && next < items.length) {
      final index = next++;
      buffers[index] = [];
      subscriptions[index] = handle(items[index]).listen(
        buffers[index]!.add,
        onError: (Object error, StackTrace stack) {
          if (stopped) return;
          controller.addError(error, stack);
          unawaited(stop().then((_) => controller.close()));
        },
        onDone: () {
          subscriptions.remove(index);
          finished.add(index);
          if (stopped) return;
          fill();
          flush();
        },
      );
    }
  }

  controller = StreamController<T>(
    onListen: () {
      if (items.isEmpty) {
        controller.close();
      } else {
        fill();
      }
    },
    onCancel: stop,
  );
  return controller.stream;
}

/// Finish enumeration and close its helper before opening metadata resources.
/// Hold only eligible PNG rows; preserve them even if native enumeration fails.
Stream<Map<String, dynamic>> enrichAppleScreenshotRecords(
  Stream<Map<String, dynamic>> source,
  Stream<Map<String, dynamic>> Function(Map<String, dynamic> row) probe, {
  int maxMetadataBytes = 64 * 1024 * 1024,
}) {
  final pending = <Map<String, dynamic>>[];
  Map<String, dynamic>? terminal;
  var sourceFailed = false;
  var queuedBytes = 0;
  var consecutiveTransportFailures = 0;
  return source
      .transform(
        StreamTransformer<
          Map<String, dynamic>,
          Map<String, dynamic>
        >.fromHandlers(
          handleError: (error, stack, sink) {
            sourceFailed = true;
            for (final row in pending) {
              sink.add({...row, '_elioPending': true});
            }
            pending.clear();
            sink.addError(error, stack);
          },
          handleDone: (sink) {
            sink.add({'_elioEnumerationDone': true});
            sink.close();
          },
        ),
      )
      .asyncExpand((row) {
        if (row['_elioPending'] == true) {
          return Stream.value(
            Map<String, dynamic>.of(row)..remove('_elioPending'),
          );
        }
        if (row['_elioEnumerationDone'] == true) {
          if (sourceFailed) return const Stream.empty();
          if (terminal == null) return Stream.fromIterable(pending);
          return _inOrderParallel([...pending, terminal!], (item) {
            if (item['event'] != null) return Stream.value(item);
            if (consecutiveTransportFailures >= 2) return Stream.value(item);
            var emitted = false;
            return probe(item)
                .transform(
                  StreamTransformer<
                    Map<String, dynamic>,
                    Map<String, dynamic>
                  >.fromHandlers(
                    handleData: (metadata, sink) {
                      if (metadata['pngMetadataIssue'] ==
                              'resource_unavailable' ||
                          metadata['pngMetadataIssue'] ==
                              'incomplete_resource') {
                        consecutiveTransportFailures++;
                      } else {
                        consecutiveTransportFailures = 0;
                      }
                      if (!emitted) {
                        emitted = true;
                        sink.add({...item, ...metadata});
                      }
                    },
                    handleError: (_, _, sink) {
                      consecutiveTransportFailures++;
                      if (!emitted) {
                        emitted = true;
                        sink.add(item);
                      }
                    },
                    handleDone: (sink) {
                      if (!emitted) sink.add(item);
                      sink.close();
                    },
                  ),
                )
                .asyncMap(enrichAppleScreenshotMetadata)
                .asyncExpand(
                  (enriched) => Stream.fromIterable([
                    enriched,
                    {...terminal!, 'event': 'scanProgress'},
                  ]),
                );
          }, applePngProbeParallelism);
        }
        if (row['event'] == 'scanCompleted' ||
            row['event'] == 'scanIncomplete') {
          terminal = row;
          return const Stream.empty();
        }
        if (terminal != null) {
          return Stream.error(
            const FormatException('Data after native scan completion'),
          );
        }
        if (row['video'] == false &&
            (row['name'] as String? ?? '').toLowerCase().endsWith('.png') &&
            row['size'] is int &&
            (row['size'] as int) > 0 &&
            (row['size'] as int) <= 16 * 1024 * 1024 &&
            queuedBytes + (row['size'] as int) <= maxMetadataBytes &&
            row['persistentId'] is String &&
            (row['persistentId'] as String).isNotEmpty) {
          queuedBytes += row['size'] as int;
          pending.add(row);
          return const Stream.empty();
        }
        return Stream.value(row);
      });
}
