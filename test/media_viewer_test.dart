import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/viewer_stage.dart';
import 'package:elio/features/usb/media_viewer.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

const phone = UsbDevice(id: 'p', name: 'Phone', manufacturer: 'Test');
final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+nmWQAAAAASUVORK5CYII=',
);
final photos = [
  UsbMedia(id: '1', name: 'first.png', size: png.length, video: false),
  UsbMedia(id: '2', name: 'second.png', size: png.length, video: false),
];

class Provider implements UsbMediaProvider {
  StreamController<List<int>>? controller;
  bool disconnected = false;
  List<int> content = png;
  @override
  Future<List<UsbDevice>> devices() async => [phone];
  @override
  Stream<UsbMedia> media(UsbDevice device) => Stream.fromIterable(photos);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      controller?.stream ??
      (disconnected
          ? Stream.error(const FileSystemException('Disconnected'))
          : Stream.value(content));
}

class CountingProvider extends Provider {
  final reads = <String, int>{};
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) {
    reads[item.id] = (reads[item.id] ?? 0) + 1;
    return super.original(device, item);
  }
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await tester.pump();
  }
}

void main() {
  testWidgets('space and arrow keys reach the video, left/right still page', (
    tester,
  ) async {
    await tester.runAsync(() async {
      var toggles = 0;
      final volumes = <double>[];
      final controls = ViewerControls()
        ..togglePlay = (() => toggles++)
        ..changeVolume = volumes.add;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaViewer(
            provider: Provider(),
            device: phone,
            items: photos,
            initialIndex: 0,
            controls: controls,
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.byType(InteractiveViewer).evaluate().isNotEmpty,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(toggles, 1);
      expect(volumes, [5.0, -5.0]);
      expect(find.text('first.png'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.text('second.png'), findsOneWidget);
      // Clicking a toolbar button must not steal the keys.
      await tester.tap(find.byTooltip('Previous'));
      await tester.pump();
      expect(find.text('first.png'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(toggles, 2);
      expect(find.text('second.png'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('shows the gallery preview while the original is loading', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = Provider()..controller = StreamController<List<int>>();
      await tester.pumpWidget(
        MaterialApp(
          home: MediaViewer(
            provider: provider,
            device: phone,
            items: photos,
            initialIndex: 0,
            previewFor: (_) async => Uint8List.fromList(png),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey('viewer-preview')).evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('viewer-preview')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('copies the next photo ahead and reuses it on navigation', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = CountingProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: MediaViewer(
            provider: provider,
            device: phone,
            items: photos,
            initialIndex: 0,
          ),
        ),
      );
      await _pumpUntil(tester, () => provider.reads['2'] == 1);
      expect(provider.reads, {'1': 1, '2': 1});
      // Let the prefetch copy finish, then open the neighbour.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.tap(find.byTooltip('Next'));
      await tester.pump();
      expect(find.text('second.png'), findsOneWidget);
      await _pumpUntil(
        tester,
        () => find.byType(InteractiveViewer).evaluate().isNotEmpty,
      );
      expect(find.byType(InteractiveViewer), findsOneWidget);
      // The first photo is copied again as the neighbour, the second is not.
      await _pumpUntil(tester, () => provider.reads['1'] == 2);
      expect(provider.reads['2'], 1);
      await tester.pumpWidget(const SizedBox());
    });
  });
  for (final language in ['en', 'ru']) {
    testWidgets('USB original unavailable has a distinct $language message', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('ru')],
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            home: MediaViewer(
              provider: Provider()..disconnected = true,
              device: phone,
              items: photos,
              initialIndex: 0,
            ),
          ),
        );
        final message = AppLocalizations(Locale(language)).text(
          'Original unavailable over USB. Unlock the phone and check that the original is downloaded, then try again.',
        );
        for (var i = 0; i < 100 && find.text(message).evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
        expect(find.text(message), findsOneWidget);
        expect(find.text('Could not open media'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }
  test('an incomplete original is distinct from decoding failure', () async {
    final stage = ViewerStage(Provider()..content = [1], phone, photos.first);
    await expectLater(stage.start(), throwsA(isA<UsbOriginalUnavailable>()));
    await stage.dispose();
  });
  testWidgets('an invalid HEIC shows localized codec and file guidance', (
    tester,
  ) async {
    if (!Platform.isWindows) return;
    final provider = Provider()..content = [1, 2, 3, 4];
    const heic = UsbMedia(id: 'bad', name: 'bad.heic', size: 4, video: false);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaViewer(
            provider: provider,
            device: phone,
            items: [heic],
            initialIndex: 0,
          ),
        ),
      );
      for (
        var i = 0;
        i < 200 &&
            find
                .textContaining('Could not decode this HEIC photo')
                .evaluate()
                .isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
      expect(
        find.textContaining('Could not decode this HEIC photo'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });
  test(
    'autoplay respects the setting and a closed or replaced viewer',
    () async {
      for (final enabled in [false, true]) {
        var plays = 0;
        await openVideoWithAutoplay(
          openPaused: () async {},
          play: () async => plays++,
          shouldPlay: () => enabled,
        );
        expect(plays, enabled ? 1 : 0);
      }
      final opened = Completer<void>();
      var active = true, plays = 0;
      final pending = openVideoWithAutoplay(
        openPaused: () => opened.future,
        play: () async => plays++,
        shouldPlay: () => active,
      );
      active = false;
      opened.complete();
      await pending;
      expect(plays, 0);
    },
  );
  test('stages original bytes on disk and removes them on disposal', () async {
    final stage = ViewerStage(Provider(), phone, photos.first);
    final file = await stage.start();
    expect(await file.readAsBytes(), png);
    await stage.dispose();
    expect(await file.exists(), isFalse);
  });
  test('rejects oversized data and device errors', () async {
    final stage = ViewerStage(Provider(), phone, photos.first, maxBytes: 1);
    await expectLater(stage.start(), throwsA(isA<FileSystemException>()));
    await stage.dispose();
    final failed = ViewerStage(
      Provider()..disconnected = true,
      phone,
      photos.first,
    );
    await expectLater(failed.start(), throwsA(isA<FileSystemException>()));
    await failed.dispose();
  });
  test('cancelling a pending copy cancels the device stream', () async {
    var cancelled = false;
    final started = Completer<void>();
    final provider = Provider()
      ..controller = StreamController<List<int>>(
        onListen: () => started.complete(),
        onCancel: () {
          cancelled = true;
        },
      );
    final stage = ViewerStage(provider, phone, photos.first);
    final result = stage.start();
    final failure = expectLater(result, throwsA(isA<FileSystemException>()));
    await started.future;
    await stage.dispose();
    await failure;
    expect(cancelled, isTrue);
  });
  testWidgets('opens photos, zooms, navigates and closes with keyboard', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => MediaViewer(
                    provider: Provider(),
                    device: phone,
                    items: photos,
                    initialIndex: 0,
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump(const Duration(milliseconds: 300));
      for (
        var i = 0;
        i < 100 && find.byType(InteractiveViewer).evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
      expect(find.text('first.png'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      final before = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!
          .value
          .getMaxScaleOnAxis();
      final controller = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!;
      final center = tester
          .getSize(find.byType(InteractiveViewer))
          .center(Offset.zero);
      final initialPoint = controller.toScene(center);
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .getMaxScaleOnAxis(),
        greaterThan(before),
      );
      expect(
        (controller.toScene(center) - initialPoint).distance,
        lessThan(0.001),
      );
      tester.view.physicalSize = const Size(1000, 700);
      await tester.pump();
      await tester.pump();
      final resizedCenter = tester
          .getSize(find.byType(InteractiveViewer))
          .center(Offset.zero);
      expect(
        (MatrixUtils.transformPoint(controller.value, resizedCenter) -
                resizedCenter)
            .distance,
        lessThan(0.01),
      );
      tester.view.resetPhysicalSize();
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('Fit to window'));
      await tester.pump();
      expect(controller.value, Matrix4.identity());
      final viewerTopLeft = tester.getTopLeft(find.byType(InteractiveViewer));
      final pointer = viewerTopLeft + Offset(center.dx * 0.7, center.dy * 0.8);
      final localPointer = pointer - viewerTopLeft;
      final anchorBefore = controller.toScene(localPointer);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: pointer,
          scrollDelta: const Offset(0, -30),
        ),
      );
      await tester.pump();
      expect(
        (controller.toScene(localPointer) - anchorBefore).distance,
        lessThan(0.01),
      );
      await tester.tap(find.byTooltip('Fit to window'));
      await tester.pump();
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.text('second.png'), findsOneWidget);
      for (
        var i = 0;
        i < 100 && find.byType(InteractiveViewer).evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value,
        Matrix4.identity(),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Open'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
