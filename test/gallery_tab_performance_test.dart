import 'dart:async';
import 'dart:typed_data';

import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _root = UsbFolder(id: 'root', name: 'Internal');
const _camera = UsbFolder(id: 'camera', name: 'Camera');
const _device = UsbDevice(
  id: 'phone',
  name: 'Phone',
  manufacturer: 'Apple Inc.',
);

List<UsbMedia> _catalog({required int photos, required int videos}) => [
  for (var i = 0; i < photos; i++)
    UsbMedia(
      id: 'photo-$i',
      name: 'IMG_$i.jpg',
      size: 1000 + i,
      video: false,
      folders: const [_root, _camera],
      authored: DateTime(
        2026,
        11,
        15,
      ).subtract(Duration(minutes: i)),
    ),
  for (var i = 0; i < videos; i++)
    UsbMedia(
      id: 'video-$i',
      name: 'VID_$i.mp4',
      size: 2000 + i,
      video: true,
      folders: const [_root, _camera],
      authored: DateTime(
        2026,
        11,
        15,
      ).subtract(Duration(minutes: i)),
    ),
];

class _PerformanceProvider implements UsbMediaProvider {
  _PerformanceProvider({
    required this.entries,
    this.gateThumbnails = false,
  });

  final List<UsbMedia> entries;
  final bool gateThumbnails;
  final List<Completer<Uint8List?>> pendingThumbnails = [];
  List<UsbDevice> available = [_device];
  int enumerations = 0;
  int thumbnails = 0;

  @override
  Future<List<UsbDevice>> devices() async => available;

  @override
  Stream<UsbMedia> media(UsbDevice device) async* {
    enumerations++;
    yield* Stream.fromIterable(entries);
  }

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) {
    thumbnails++;
    if (!gateThumbnails) return Future<Uint8List?>.value();
    final completer = Completer<Uint8List?>();
    pendingThumbnails.add(completer);
    return completer.future;
  }

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      Stream.value(const []);
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 250 && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

Future<void> _switchTab(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void _completePending(_PerformanceProvider provider) {
  for (final completer in provider.pendingThumbnails) {
    if (!completer.isCompleted) completer.complete(null);
  }
  provider.pendingThumbnails.clear();
}

void main() {
  testWidgets(
    'deep Photos -> Videos -> Photos only builds and requests the visible range',
    (tester) async {
      await tester.runAsync(() async {
        final provider = _PerformanceProvider(
          entries: _catalog(photos: 996, videos: 33),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await _waitFor(tester, find.text('All (1029)'));
        await _switchTab(tester, 'Photos (996)');

        final gallery = find.byKey(const ValueKey('media-gallery'));
        final controller = tester
            .widget<CustomScrollView>(gallery)
            .controller!;
        final deepOffset = controller.position.maxScrollExtent * 0.75;
        controller.jumpTo(deepOffset);
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(0));

        final beforeSwitch = provider.thumbnails;
        var clock = Stopwatch()..start();
        await tester.tap(find.text('Videos (33)'));
        await tester.pump();
        final toVideosMs = clock.elapsedMilliseconds;
        await tester.pumpAndSettle();
        expect(controller.offset, lessThan(1));
        final afterVideos = provider.thumbnails;

        clock = Stopwatch()..start();
        await tester.tap(find.text('Photos (996)'));
        await tester.pump();
        final backToPhotosMs = clock.elapsedMilliseconds;
        await tester.pumpAndSettle();
        final backRequests = provider.thumbnails - afterVideos;

        debugPrint(
          'Gallery tab switch (996 photos + 33 videos): '
          'toVideos=${toVideosMs}ms (+${afterVideos - beforeSwitch} requests), '
          'backToPhotos=${backToPhotosMs}ms (+$backRequests requests), '
          'restoredOffset=${controller.offset.toStringAsFixed(0)}.',
        );

        expect(controller.offset, closeTo(deepOffset, 1));
        expect(find.byType(Card).evaluate().length, lessThan(100));
        expect(backRequests, lessThan(200));
        // The pre-fix variable-extent list needed seconds here because it laid
        // out every preceding row before reaching the restored offset.
        expect(backToPhotosMs, lessThan(1500));
        expect(toVideosMs, lessThan(1500));
        expect(provider.enumerations, 1);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
      });
    },
  );

  testWidgets('a 5,000 item catalog switches tabs without a layout spike', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = _PerformanceProvider(
        entries: _catalog(photos: 5000, videos: 100),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await _waitFor(tester, find.text('All (5100)'));
      await _switchTab(tester, 'Photos (5000)');

      final gallery = find.byKey(const ValueKey('media-gallery'));
      final controller = tester
          .widget<CustomScrollView>(gallery)
          .controller!;
      final deepOffset = controller.position.maxScrollExtent * 0.9;
      controller.jumpTo(deepOffset);
      await tester.pumpAndSettle();

      final beforeSwitch = provider.thumbnails;
      var clock = Stopwatch()..start();
      await tester.tap(find.text('Videos (100)'));
      await tester.pump();
      final toVideosMs = clock.elapsedMilliseconds;
      await tester.pumpAndSettle();

      clock = Stopwatch()..start();
      await tester.tap(find.text('Photos (5000)'));
      await tester.pump();
      final backToPhotosMs = clock.elapsedMilliseconds;
      await tester.pumpAndSettle();

      debugPrint(
        'Gallery tab switch (5,000 photos + 100 videos): '
        'toVideos=${toVideosMs}ms, backToPhotos=${backToPhotosMs}ms, '
        'requests=${provider.thumbnails - beforeSwitch}, '
        'cards=${find.byType(Card).evaluate().length}.',
      );

      expect(controller.offset, closeTo(deepOffset, 1));
      expect(backToPhotosMs, lessThan(3000));
      expect(toVideosMs, lessThan(3000));
      expect(find.byType(Card).evaluate().length, lessThan(100));
      expect(provider.thumbnails - beforeSwitch, lessThan(300));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('rapid tab switching keeps offsets and never re-enumerates', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      final provider = _PerformanceProvider(
        entries: _catalog(photos: 2000, videos: 80),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await _waitFor(tester, find.text('All (2080)'));
      final gallery = find.byKey(const ValueKey('media-gallery'));
      final controller = tester.widget<CustomScrollView>(gallery).controller!;
      final deepOffset = controller.position.maxScrollExtent * 0.6;
      controller.jumpTo(deepOffset);
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));

      for (final label in [
        'Photos (2000)',
        'Videos (80)',
        'Screenshots (0)',
        'Folders (2)',
        'All (2080)',
        'Videos (80)',
        'All (2080)',
      ]) {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(controller.offset, closeTo(deepOffset, 1));
      expect(provider.enumerations, 1);
      expect(find.byType(Card).evaluate().length, lessThan(100));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('pending thumbnails do not block navigation and settle quietly', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = _PerformanceProvider(
        entries: _catalog(photos: 120, videos: 12),
        gateThumbnails: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await _waitFor(tester, find.text('All (132)'));
      for (var i = 0; i < 100 && provider.pendingThumbnails.length < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(provider.pendingThumbnails.length, 3);

      await _switchTab(tester, 'Videos (12)');
      expect(find.byType(Card), findsWidgets);

      _completePending(provider);
      await tester.pumpAndSettle();
      // Waiting requests must be served after the in-flight ones finish.
      expect(provider.thumbnails, greaterThan(3));

      await tester.pumpWidget(const SizedBox());
      final afterDispose = provider.thumbnails;
      _completePending(provider);
      await tester.pump();
      expect(provider.thumbnails, afterDispose);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('selection and origin filters survive deep tab switching', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = _PerformanceProvider(
        entries: _catalog(photos: 300, videos: 10),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await _waitFor(tester, find.text('All (310)'));

      final firstCard = find
          .ancestor(of: find.text('IMG_0.jpg'), matching: find.byType(Card))
          .first;
      await tester.ensureVisible(firstCard);
      await tester.pump();
      await tester.tap(
        find.descendant(of: firstCard, matching: find.byType(Checkbox)),
      );
      await tester.pump();
      expect(find.textContaining('1 selected'), findsOneWidget);

      // Exclude an origin that has no media, so the filter is active without
      // hiding the photos we are about to scroll through.
      await tester.tap(find.byTooltip('Media origin filters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Downloaded media'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('active-filter-banner')),
        findsOneWidget,
      );

      final gallery = find.byKey(const ValueKey('media-gallery'));
      final controller = tester.widget<CustomScrollView>(gallery).controller!;
      controller.jumpTo(controller.position.maxScrollExtent * 0.8);
      await tester.pumpAndSettle();

      await _switchTab(tester, 'Videos (10)');
      await _switchTab(tester, 'Photos (300)');

      expect(find.textContaining('1 selected'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('active-filter-banner')),
        findsOneWidget,
      );

      controller.jumpTo(0);
      await tester.pumpAndSettle();
      final restoredCard = find
          .ancestor(of: find.text('IMG_0.jpg'), matching: find.byType(Card))
          .first;
      expect(
        tester
            .widget<Checkbox>(
              find.descendant(
                of: restoredCard,
                matching: find.byType(Checkbox),
              ),
            )
            .value,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('deep scroll survives disconnect and reconnect without stale state', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = _PerformanceProvider(
        entries: _catalog(photos: 300, videos: 10),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await _waitFor(tester, find.text('All (310)'));
      final gallery = find.byKey(const ValueKey('media-gallery'));
      final controller = tester.widget<CustomScrollView>(gallery).controller!;
      controller.jumpTo(controller.position.maxScrollExtent * 0.7);
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));

      provider.available = [];
      await tester.tap(find.byTooltip('Refresh devices'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Connect your phone with a USB cable'), findsOneWidget);

      provider.available = [_device];
      await tester.tap(find.byTooltip('Refresh devices'));
      await _waitFor(tester, find.text('All (310)'));
      await tester.pumpAndSettle();
      expect(controller.offset, lessThan(1));
      expect(find.byType(Card), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
