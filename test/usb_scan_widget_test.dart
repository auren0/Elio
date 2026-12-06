import 'dart:async';
import 'dart:typed_data';

import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const phone = UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Test');
const photo = UsbMedia(id: 'a', name: 'IMG_0001.JPG', size: null, video: false);

class ScanProvider implements UsbMediaProvider, UsbMediaScanAware {
  final streams = <StreamController<UsbMedia>>[];
  final callbacks = <void Function(UsbScanProgress)?>[];
  List<UsbDevice> available = [phone];
  int deviceScans = 0;
  Completer<void>? cancellationGate;
  bool misreport = false;
  @override
  Future<List<UsbDevice>> devices() async {
    deviceScans++;
    return available;
  }

  @override
  Stream<UsbMedia> media(UsbDevice device) => scan(device);
  @override
  Stream<UsbMedia> scan(
    UsbDevice device, {
    void Function(UsbScanProgress)? onProgress,
  }) {
    final gate = cancellationGate;
    final stream = StreamController<UsbMedia>(
      onCancel: () => gate?.future ?? Future<void>.value(),
    );
    streams.add(stream);
    var photos = 0, videos = 0;
    var last = const UsbScanProgress();
    void notify() => onProgress?.call(
      UsbScanProgress(
        foldersVisited: last.foldersVisited,
        errors: last.errors,
        lastError: last.lastError,
        mediaAccepted: photos + videos + (misreport ? 1 : 0),
        photosAccepted: photos,
        videosAccepted: videos,
        skippedServiceFolders: last.skippedServiceFolders,
      ),
    );
    callbacks.add((update) {
      last = update;
      notify();
    });
    return stream.stream.map((item) {
      if (item.video) {
        videos++;
      } else {
        photos++;
      }
      notify();
      return item;
    });
  }

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async =>
      throw StateError('preview failed');
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      const Stream.empty();
}

Future<void> pumpScan(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  testWidgets('protected service folders are a note, not a scan warning', (
    tester,
  ) async {
    final provider = ScanProvider();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UsbImportScreen(provider: provider)),
      ),
    );
    await pumpScan(tester);
    provider.streams.single
      ..add(photo)
      ..add(
        const UsbMedia(
          id: 'svc',
          name: 'cache.jpg',
          size: null,
          video: false,
          folders: [
            UsbFolder(id: 's', name: 'Internal storage'),
            UsbFolder(id: 'd', name: '.thumbnails'),
          ],
        ),
      );
    provider.callbacks.last!(const UsbScanProgress(skippedServiceFolders: 2));
    unawaited(provider.streams.single.close());
    await pumpScan(tester);
    expect(find.text('Folders protected by Android: 2'), findsOneWidget);
    expect(find.text('Service files hidden: 1'), findsOneWidget);
    expect(
      find.text('Catalog counts do not match discovery. Retry the scan.'),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('catalog mismatch remains visible with retry and partial media', (
    tester,
  ) async {
    final provider = ScanProvider()..misreport = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UsbImportScreen(provider: provider)),
      ),
    );
    await pumpScan(tester);
    provider.streams.single.add(photo);
    unawaited(provider.streams.single.close());
    await pumpScan(tester);
    expect(
      find.text('Catalog counts do not match discovery. Retry the scan.'),
      findsOneWidget,
    );
    expect(find.text('Scan completed.'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('All (1)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'diagnostics separate accepted, catalog, filtered and failed thumbnails',
    (tester) async {
      final provider = ScanProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await pumpScan(tester);
      provider.streams.single.add(photo);
      unawaited(provider.streams.single.close());
      await pumpScan(tester);
      await tester.tap(find.text('Videos (0)'));
      await pumpScan(tester);
      await tester.tap(find.byTooltip('USB pipeline diagnostics'));
      await pumpScan(tester);
      expect(find.text('Media accepted: 1'), findsOneWidget);
      expect(find.text('Catalog media: 1'), findsOneWidget);
      expect(find.text('Visible after filters: 0'), findsOneWidget);
      expect(find.textContaining('Thumbnail errors: 1'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await pumpScan(tester);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'partial gallery, accurate counts, retry and thumbnail independence',
    (tester) async {
      final provider = ScanProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await pumpScan(tester);
      provider.streams.single.add(photo);
      provider.callbacks.single!(
        const UsbScanProgress(
          foldersVisited: 12,
          errors: 1,
          lastError: 'folder x',
        ),
      );
      await pumpScan(tester);
      expect(find.textContaining('Media discovered: 1'), findsOneWidget);
      expect(find.textContaining('Folders visited: 12'), findsOneWidget);
      expect(find.text('IMG_0001.JPG'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsWidgets);
      provider.streams.single.addError(
        const UsbMediaScanIncomplete('folder x'),
      );
      await pumpScan(tester);
      expect(
        find.text(
          'Scan incomplete — some folders or objects could not be read.',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('IMG_0001.JPG'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await pumpScan(tester);
      expect(provider.streams.length, 2);
      provider.streams.last.add(photo);
      unawaited(provider.streams.last.close());
      await pumpScan(tester);
      expect(find.text('Scan completed.'), findsOneWidget);
      expect(find.text('All (1)'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'rapid refresh cancellation and stale callbacks cannot overwrite latest scan',
    (tester) async {
      final gate = Completer<void>();
      final provider = ScanProvider()..cancellationGate = gate;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await pumpScan(tester);
      await tester.tap(find.text('Reload media'));
      await tester.pump();
      await tester.tap(find.text('Reload media'));
      await tester.pump();
      provider.callbacks.first!(
        const UsbScanProgress(foldersVisited: 999, errors: 999),
      );
      provider.cancellationGate = null;
      gate.complete();
      await pumpScan(tester);
      expect(provider.streams.length, 2);
      provider.streams.last.add(photo);
      unawaited(provider.streams.last.close());
      await pumpScan(tester);
      provider.callbacks.first!(const UsbScanProgress(foldersVisited: 999));
      await pumpScan(tester);
      expect(find.textContaining('999'), findsNothing);
      expect(find.text('Scan completed.'), findsOneWidget);
      expect(find.text('All (1)'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('disconnect invalidates buffered media and late completion', (
    tester,
  ) async {
    final provider = ScanProvider();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UsbImportScreen(
            provider: provider,
            pollInterval: const Duration(seconds: 2),
          ),
        ),
      ),
    );
    await pumpScan(tester);
    provider.streams.single.add(photo);
    await tester.pump();
    provider.available = [];
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 2));
      await pumpScan(tester);
    }
    expect(provider.deviceScans, greaterThan(1));
    provider.callbacks.first!(const UsbScanProgress(foldersVisited: 999));
    await pumpScan(tester);
    expect(find.text('IMG_0001.JPG'), findsNothing);
    expect(find.text('Scan completed.'), findsNothing);
    provider.available = [phone];
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 2));
      await pumpScan(tester);
    }
    expect(provider.streams.length, 2);
    provider.streams.last.add(photo);
    unawaited(provider.streams.last.close());
    await pumpScan(tester);
    expect(find.text('All (1)'), findsOneWidget);
    expect(find.text('Scan completed.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('scan status strings have Russian translations', () {
    const ru = AppLocalizations(Locale('ru'));
    for (final text in [
      'Scanning media…',
      'Scan completed.',
      'Scan incomplete — some folders or objects could not be read.',
      'Scan failed — retry available.',
      'Media discovered',
      'Folders visited',
      'Enumeration errors',
      'Stop scan',
    ]) {
      expect(ru.text(text), isNot(text));
    }
  });
}
