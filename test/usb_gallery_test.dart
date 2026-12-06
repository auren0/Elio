import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:elio/core/settings/appearance_settings.dart';
import 'package:elio/core/usb/copy_history.dart';
import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/core/usb/source_deletion_capability.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const root = UsbFolder(id: 'root', name: 'Internal');
const camera = UsbFolder(id: 'camera', name: 'Camera');
const pictures = UsbFolder(id: 'pictures', name: 'Pictures');
const shots = UsbFolder(id: 'shots', name: 'Screenshots');
const device = UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Android');
final sample = <UsbMedia>[
  UsbMedia(
    id: 'cam',
    name: 'cam.jpg',
    size: 3,
    video: false,
    folders: const [root, camera],
    authored: DateTime(2026, 11, 28),
  ),
  UsbMedia(
    id: 'shot',
    name: 'shot.png',
    size: 2,
    video: false,
    folders: const [root, pictures, shots],
    created: DateTime(2026, 11, 27),
  ),
  UsbMedia(
    id: 'vid',
    name: 'clip.mp4',
    size: 1,
    video: true,
    duration: const Duration(seconds: 155),
    folders: const [root, camera],
  ),
];

class GalleryProvider implements UsbMediaProvider {
  GalleryProvider(this.entries);
  final List<UsbMedia> entries;
  int enumerations = 0, thumbnails = 0;
  Object? scanError, thumbnailError;
  @override
  Future<List<UsbDevice>> devices() async => [device];
  @override
  Stream<UsbMedia> media(UsbDevice device) async* {
    enumerations++;
    yield* Stream.fromIterable(entries);
    if (scanError != null) throw scanError!;
  }

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async {
    thumbnails++;
    if (thumbnailError != null) throw thumbnailError!;
    return null;
  }

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) => Stream.value(
    List.filled(
      item.size!,
      item.id == 'cam'
          ? 1
          : item.id == 'shot'
          ? 2
          : 3,
    ),
  );
}

class ThumbnailGalleryProvider extends GalleryProvider {
  ThumbnailGalleryProvider(super.entries, this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => bytes;
}

/// Keeps the scan open until [finish] so tests can look at the gallery
/// while discovery is still running.
class OpenScanProvider extends GalleryProvider {
  OpenScanProvider(super.entries);
  final finish = Completer<void>();
  @override
  Stream<UsbMedia> media(UsbDevice device) async* {
    enumerations++;
    yield* Stream.fromIterable(entries);
    await finish.future;
  }
}

class OpenAppleScanProvider extends OpenScanProvider {
  OpenAppleScanProvider(super.entries, this.apple);
  final UsbDevice apple;
  @override
  Future<List<UsbDevice>> devices() async => [apple];
}

class FlakyThumbnailProvider extends GalleryProvider {
  FlakyThumbnailProvider(super.entries);
  int failures = 1;
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async {
    thumbnails++;
    if (failures-- > 0) {
      throw const FileSystemException('transient thumbnail failure');
    }
    return null;
  }
}

class DeviceGalleryProvider extends GalleryProvider {
  DeviceGalleryProvider(super.entries, this.customDevice);
  final UsbDevice customDevice;
  @override
  Future<List<UsbDevice>> devices() async => [customDevice];
}

class MutableGalleryProvider extends GalleryProvider {
  MutableGalleryProvider(super.entries);
  List<UsbDevice> available = [device];
  @override
  Future<List<UsbDevice>> devices() async => available;
}

class CapabilityProvider extends GalleryProvider
    implements UsbSourceDeletionAware {
  CapabilityProvider(super.entries, this.capability);
  final SourceDeletionCapability capability;
  @override
  Future<SourceDeletionCapability> sourceDeletionCapability(
    UsbDevice device,
  ) async => capability;
}

class GalleryPicker extends picker.FilePickerPlatform {
  GalleryPicker(this.path);
  final String path;
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    picker.AndroidOptions androidOptions = const picker.AndroidOptions(),
    picker.WindowsOptions windowsOptions = const picker.WindowsOptions(),
    picker.LinuxOptions linuxOptions = const picker.LinuxOptions(),
    picker.DarwinOptions darwinOptions = const picker.DarwinOptions(),
    picker.WebOptions webOptions = const picker.WebOptions(),
  }) async => path;
}

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 150 && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

Future<Uint8List> onePixelPng(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
      .drawRect(const Rect.fromLTWH(0, 0, 1, 1), Paint()..color = color);
  final image = await recorder.endRecording().toImage(1, 1);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Future<void> tab(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> showInFolderFor(WidgetTester tester, String name) async {
  final card = find
      .ancestor(of: find.text(name), matching: find.byType(Card))
      .first;
  await tester.ensureVisible(card);
  await tester.pump();
  await tester.tap(
    find.descendant(of: card, matching: find.byTooltip('Media actions')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Show in folder'));
  await tester.pumpAndSettle();
}

Future<void> toggleCard(WidgetTester tester, String name) async {
  final card = find
      .ancestor(of: find.text(name), matching: find.byType(Card))
      .first;
  await tester.ensureVisible(card);
  await tester.pump();
  await tester.tap(find.descendant(of: card, matching: find.byType(Checkbox)));
  await tester.pump();
}

void main() {
  testWidgets('show in folder uses the selected object identity', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = GalleryProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      expect(find.textContaining('Content date'), findsWidgets);
      final card = find
          .ancestor(of: find.text('cam.jpg'), matching: find.byType(Card))
          .first;
      await tester.ensureVisible(card);
      await tester.pump();
      await tester.tap(
        find.descendant(of: card, matching: find.byType(Checkbox)),
      );
      await tester.pump();
      await tester.tap(
        find.descendant(of: card, matching: find.byTooltip('Media actions')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show in folder'));
      await tester.pumpAndSettle();
      expect(find.text('Located in this folder'), findsOneWidget);
      expect(find.text('1 selected · 2 items'), findsOneWidget);
      expect(provider.enumerations, 1);
      await tab(tester, 'All (3)');
      await tester.scrollUntilVisible(
        find.text('clip.mp4'),
        100,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('media-gallery')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await waitFor(tester, find.text('clip.mp4'));
      final videoCard = find
          .ancestor(of: find.text('clip.mp4'), matching: find.byType(Card))
          .first;
      await tester.ensureVisible(videoCard);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: videoCard,
          matching: find.byTooltip('Media actions'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show in folder'));
      await tester.pumpAndSettle();
      expect(find.text('Located in this folder'), findsOneWidget);
      expect(provider.enumerations, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets(
    'origin filter hides items without re-enumerating or clearing selection',
    (tester) async {
      await tester.runAsync(() async {
        final cameraFolder = [
          const UsbFolder(id: 'dcim', name: 'DCIM'),
          const UsbFolder(id: 'camera', name: 'Camera'),
        ];
        final media = [
          UsbMedia(
            id: 'camera',
            name: 'camera.jpg',
            size: 1,
            video: false,
            folders: cameraFolder,
          ),
          const UsbMedia(
            id: 'unknown',
            name: 'unknown.jpg',
            size: 1,
            video: false,
          ),
        ];
        final provider = GalleryProvider(media);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('camera.jpg'));
        await tester.tap(find.text('Select all'));
        await tester.pump();
        await tester.tap(find.byTooltip('Media origin filters'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Unknown origin'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(find.text('unknown.jpg'), findsNothing);
        expect(find.text('2 selected · 1 item'), findsOneWidget);
        expect(provider.enumerations, 1);
        await tester.pumpWidget(const SizedBox());
      });
    },
  );
  testWidgets('shows available video duration in the gallery', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tab(tester, 'Videos (1)');
      await waitFor(tester, find.text('clip.mp4'));
      expect(find.text('02:35'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('reuses in-memory thumbnail requests across rebuilds', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = GalleryProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.ensureVisible(find.text('cam.jpg'));
      await tester.pump();
      final requests = provider.thumbnails;
      expect(requests, greaterThan(0));
      await tester.tap(find.text('cam.jpg'));
      await tester.pump();
      await tester.tap(find.text('cam.jpg'));
      await tester.pump();
      expect(provider.thumbnails, requests);
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('loads thumbnails while the scan is still running', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = OpenScanProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      final clock = Stopwatch()..start();
      while (provider.thumbnails == 0 &&
          clock.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(provider.finish.isCompleted, isFalse);
      expect(provider.thumbnails, greaterThan(0));
      provider.finish.complete();
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('iPhone previews wait for the scan, Android ones do not', (
    tester,
  ) async {
    await tester.runAsync(() async {
      const iphone = UsbDevice(
        id: 'iphone-device',
        name: 'iPhone',
        manufacturer: 'Apple',
      );
      final provider = OpenAppleScanProvider(sample, iphone);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(provider.thumbnails, 0);
      provider.finish.complete();
      final clock = Stopwatch()..start();
      while (provider.thumbnails == 0 &&
          clock.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(provider.thumbnails, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('shows a clear placeholder when a preview is unavailable', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = GalleryProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      final clock = Stopwatch()..start();
      while (find.text('No preview').evaluate().isEmpty &&
          clock.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(find.text('No preview'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });
  });
  testWidgets('filtered selection survives tab changes and imports originals', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('elio_filtered_');
      final old = picker.FilePickerPlatform.instance;
      picker.FilePickerPlatform.instance = GalleryPicker(folder.path);
      final provider = GalleryProvider(sample);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('cam.jpg'));
        await tester.ensureVisible(find.text('cam.jpg'));
        await tester.pump();
        await tester.tap(find.text('cam.jpg'));
        await tester.pump();
        await tab(tester, 'Screenshots (1)');
        expect(find.text('cam.jpg'), findsNothing);
        expect(find.text('shot.png'), findsOneWidget);
        await tester.ensureVisible(find.text('shot.png'));
        await tester.pump();
        await tester.tap(find.text('shot.png'));
        await tester.pump();
        expect(find.text('2 selected · 1 item'), findsOneWidget);
        await tab(tester, 'Videos (1)');
        expect(find.text('clip.mp4'), findsOneWidget);
        expect(find.text('2 selected · 1 item'), findsOneWidget);
        expect(provider.enumerations, 1);
        await tester.tap(find.text('Choose folder'));
        await tester.pump();
        await tester.tap(find.text('Copy'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Selected files include items hidden'),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, 'Copy'),
          ),
        );
        for (
          var i = 0;
          i < 150 &&
              find
                  .textContaining('Copy finished. See results below.')
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        expect(await File('${folder.path}/cam.jpg').readAsBytes(), [1, 1, 1]);
        expect(await File('${folder.path}/shot.png').readAsBytes(), [2, 2]);
        expect(await File('${folder.path}/clip.mp4').exists(), isFalse);
        await tester.pumpWidget(const SizedBox());
      } finally {
        picker.FilePickerPlatform.instance = old;
        await folder.delete(recursive: true);
      }
    });
  });

  testWidgets('navigates discovered folders and preserves selection', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = GalleryProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tester.ensureVisible(find.text('cam.jpg'));
      await tester.pump();
      await tester.tap(find.text('cam.jpg'));
      await tester.pump();
      await tab(tester, 'Folders (4)');
      await tester.tap(find.text('Internal'));
      await tester.pump();
      await tester.tap(find.text('Pictures'));
      await tester.pump();
      await tester.tap(find.text('Screenshots'));
      await tester.pump();
      expect(find.text('shot.png'), findsOneWidget);
      expect(find.text('1 selected · 1 item'), findsOneWidget);
      await tester.tap(find.byTooltip('Back to parent folder'));
      await tester.pump();
      expect(find.text('Screenshots'), findsOneWidget);
      expect(provider.enumerations, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('clips ink effects and leaves space before the gallery', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      final toolbar = find.byKey(const ValueKey('selection-toolbar'));
      expect(toolbar, findsOneWidget);
      expect(tester.getSize(toolbar).height, lessThanOrEqualTo(48));
      expect(
        tester
            .getSize(find.byKey(const ValueKey('selection-toolbar-spacing')))
            .height,
        8,
      );
      expect(
        find.descendant(of: toolbar, matching: find.text('Copy')),
        findsOneWidget,
      );
      final cardFinder = find
          .ancestor(of: find.text('cam.jpg'), matching: find.byType(Card))
          .first;
      final card = tester.widget<Card>(cardFinder);
      final ink = tester.widget<InkWell>(
        find.descendant(of: cardFinder, matching: find.byType(InkWell)).first,
      );
      expect(card.clipBehavior, Clip.antiAlias);
      final shape = card.shape! as RoundedRectangleBorder;
      expect(ink.borderRadius, shape.borderRadius);
      final summary = find.text('0 selected · 3 items');
      final bottom = tester.getBottomLeft(summary).dy;
      final top = tester
          .getTopLeft(find.byKey(const ValueKey('media-gallery')))
          .dy;
      expect(top - bottom, greaterThanOrEqualTo(14));
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('large gallery builds only visible cards', (tester) async {
    await tester.runAsync(() async {
      final clock = Stopwatch()..start();
      final media = List.generate(
        6000,
        (i) => UsbMedia(
          id: '$i',
          name: 'file-$i.jpg',
          size: 1,
          video: false,
          folders: const [root, camera],
          created: DateTime(2026, 1 + i % 12, 1 + i % 28),
        ),
      );
      final provider = GalleryProvider(media);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      while (find.byType(Card).evaluate().isEmpty &&
          clock.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      final firstCardMs = clock.elapsedMilliseconds;
      await waitFor(tester, find.text('All (6000)'));
      final allMs = clock.elapsedMilliseconds;
      expect(find.byType(Card).evaluate().length, lessThan(80));
      expect(provider.thumbnails, lessThan(100));
      final beforeScroll = provider.thumbnails;
      await tester.drag(
        find.byKey(const ValueKey('media-gallery')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      final afterDown = provider.thumbnails;
      await tester.drag(
        find.byKey(const ValueKey('media-gallery')),
        const Offset(0, 500),
      );
      await tester.pumpAndSettle();
      final afterReturn = provider.thumbnails;
      debugPrint(
        'Synthetic 6000-item gallery: first card ${firstCardMs}ms; full count ${allMs}ms; thumbnail requests initial=$beforeScroll down=$afterDown returned=$afterReturn (provider returns no images).',
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('reports thumbnail errors without disabling media selection', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = GalleryProvider(sample)
        ..thumbnailError = const FileSystemException('device unavailable');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(
        tester,
        find.textContaining('Some previews could not be loaded'),
      );
      expect(find.text('cam.jpg'), findsOneWidget);
      final card = find
          .ancestor(of: find.text('cam.jpg'), matching: find.byType(Card))
          .first;
      await tester.tap(
        find.descendant(of: card, matching: find.byType(Checkbox)),
      );
      await tester.pump();
      expect(find.text('1 selected · 3 items'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('retries a transient thumbnail failure without warning', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = FlakyThumbnailProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      final clock = Stopwatch()..start();
      while (provider.thumbnails < 2 &&
          clock.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(provider.thumbnails, greaterThanOrEqualTo(2));
      expect(
        find.textContaining('Some previews could not be loaded'),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('explains why Copy is disabled and shows the destination', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('elio_ux_');
      final old = picker.FilePickerPlatform.instance;
      picker.FilePickerPlatform.instance = GalleryPicker(folder.path);
      final provider = GalleryProvider(sample);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('cam.jpg'));
        expect(find.text('Choose folder'), findsOneWidget);
        expect(find.text('Select at least one file to copy.'), findsOneWidget);
        final copy = find.widgetWithText(FilledButton, 'Copy');
        expect(tester.widget<FilledButton>(copy).onPressed, isNull);

        await tester.tap(find.text('Select all'));
        await tester.pump();
        expect(
          find.text('Choose a destination folder before copying.'),
          findsOneWidget,
        );
        expect(tester.widget<FilledButton>(copy).onPressed, isNull);

        await tester.tap(find.text('Choose folder'));
        await tester.pumpAndSettle();
        expect(find.text('Change folder'), findsOneWidget);
        expect(
          find.text('Choose a destination folder before copying.'),
          findsNothing,
        );
        expect(find.byTooltip(folder.path), findsWidgets);
        expect(tester.widget<FilledButton>(copy).onPressed, isNotNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        picker.FilePickerPlatform.instance = old;
        await folder.delete(recursive: true);
      }
    });
  });

  testWidgets('bottom toolbar adapts to narrow widths without overflow', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(380, 700));
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(provider: GalleryProvider(sample)),
            ),
          ),
        );
        await waitFor(tester, find.text('cam.jpg'));
        await tester.pumpAndSettle();
        expect(find.text('Choose folder'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('media-select-control')),
          findsWidgets,
        );
        expect(
          find.byKey(const ValueKey('media-actions-control')),
          findsWidgets,
        );
        await tester.tap(find.text('Select all'));
        await tester.pump();
        expect(find.byTooltip('Clear selection'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.binding.setSurfaceSize(null);
      }
    });
  });

  testWidgets('clears hidden selections without changing active filters', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tester.tap(find.text('Select all'));
      await tester.pump();
      expect(find.text('3 selected · 3 items'), findsOneWidget);

      await tester.tap(find.byTooltip('Media origin filters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unknown origin'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('cam.jpg'), findsNothing);
      expect(find.text('3 selected · 1 item'), findsOneWidget);

      await tester.tap(find.byTooltip('Clear selection'));
      await tester.pump();
      expect(find.text('0 selected · 1 item'), findsOneWidget);
      expect(find.byTooltip('Clear selection'), findsNothing);

      await tester.tap(find.byTooltip('Media origin filters'));
      await tester.pumpAndSettle();
      final unknown = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Unknown origin'),
      );
      expect(unknown.value, isFalse);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('0 selected · 1 item'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('keeps large selected counts readable and preserves scroll', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final media = List.generate(
        3154,
        (index) => UsbMedia(
          id: '$index',
          name: 'file-$index.jpg',
          size: 1,
          video: false,
          folders: const [root, camera],
          created: DateTime(2026, 1, 1).add(Duration(minutes: index)),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(media)),
          ),
        ),
      );
      await waitFor(tester, find.text('All (3154)'));
      await tester.tap(find.text('Select all'));
      await tester.pump();
      expect(find.text('3,154'), findsOneWidget);
      expect(find.text('3,154 selected · 3,154 items'), findsOneWidget);
      expect(find.byTooltip('Clear selection'), findsOneWidget);

      final gallery = find.byKey(const ValueKey('media-gallery'));
      final controller = tester.widget<CustomScrollView>(gallery).controller!;
      await tester.drag(gallery, const Offset(0, -500));
      await tester.pumpAndSettle();
      final scrollOffset = controller.offset;
      expect(scrollOffset, greaterThan(0));

      await tester.tap(find.byTooltip('Clear selection'));
      await tester.pump();
      expect(find.text('0 selected · 3,154 items'), findsOneWidget);
      expect(find.text('3,154'), findsNothing);
      expect(find.byTooltip('Clear selection'), findsNothing);
      expect(controller.offset, scrollOffset);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('collapses scan details and remembers grid density', (
    tester,
  ) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppearanceSettings();
      await settings.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(
              provider: GalleryProvider(sample),
              settings: settings,
            ),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      final card = find
          .ancestor(of: find.text('cam.jpg'), matching: find.byType(Card))
          .first;
      final comfortableWidth = tester.getSize(card).width;
      expect(
        find.byKey(const ValueKey('compact-scan-status')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('toggle-scan-panel')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('compact-scan-status')),
        findsOneWidget,
      );
      expect(settings.scanPanelCollapsed, isTrue);

      await tester.tap(find.byKey(const ValueKey('grid-density-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dense grid'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(settings.gridDensity, GalleryGridDensity.dense);
      expect(
        tester.getSize(card).width,
        lessThan(comfortableWidth - 20),
      );

      final restored = AppearanceSettings();
      await restored.load();
      expect(restored.scanPanelCollapsed, isTrue);
      expect(restored.gridDensity, GalleryGridDensity.dense);
      settings.dispose();
      restored.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('restores per-tab scroll offsets after switching tabs', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final media = <UsbMedia>[
        for (var i = 0; i < 80; i++)
          UsbMedia(
            id: 'cam-$i',
            name: 'cam-$i.jpg',
            size: 1,
            video: false,
            folders: const [root, camera],
            created: DateTime(2026, 1, 1).add(Duration(minutes: i)),
          ),
        for (var i = 0; i < 80; i++)
          UsbMedia(
            id: 'shot-$i',
            name: 'shot-$i.png',
            size: 1,
            video: false,
            folders: const [root, pictures, shots],
            created: DateTime(2026, 1, 1).add(Duration(minutes: i)),
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: GalleryProvider(media))),
        ),
      );
      await waitFor(tester, find.text('All (160)'));
      final gallery = find.byKey(const ValueKey('media-gallery'));
      final controller = tester.widget<CustomScrollView>(gallery).controller!;
      await tester.drag(gallery, const Offset(0, -420));
      await tester.pumpAndSettle();
      final allOffset = controller.offset;
      expect(allOffset, greaterThan(0));

      await tab(tester, 'Screenshots (80)');
      expect(controller.offset, lessThan(1));
      await tester.drag(gallery, const Offset(0, -260));
      await tester.pumpAndSettle();
      final shotsOffset = controller.offset;
      expect(shotsOffset, greaterThan(0));

      await tab(tester, 'All (160)');
      expect(controller.offset, closeTo(allOffset, 1));
      await tab(tester, 'Screenshots (80)');
      expect(controller.offset, closeTo(shotsOffset, 1));
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('shows verified copied originals from history', (tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({
        CopyHistoryStore.storageKey: jsonEncode([
          CopyHistoryEntry(
            fileName: 'cam.jpg',
            sourceObjectId: 'cam',
            sourceFolder: 'Internal / Camera',
            deviceId: device.id,
            deviceName: device.name,
            sourceSize: 3,
            destinationPath: r'C:\Copies\cam.jpg',
            verified: true,
            copiedAt: DateTime.utc(2026, 11, 11),
            sourceSha256: 'a' * 64,
          ).toJson(),
        ]),
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show copied originals on device'));
      await waitFor(tester, find.textContaining('Showing copied originals'));
      final card = find
          .ancestor(of: find.text('cam.jpg'), matching: find.byType(Card))
          .first;
      expect(
        find.descendant(of: card, matching: find.byTooltip('Source verified')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('reports deletion capability but keeps Move disabled', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = CapabilityProvider(
        sample,
        SourceDeletionCapability.reportedAvailable,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
      final move = find.ancestor(
        of: find.textContaining('reports delete support'),
        matching: find.byType(PopupMenuItem<String>),
      );
      expect(move, findsOneWidget);
      expect(tester.widget<PopupMenuItem<String>>(move).enabled, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('shows in folder from Photos date view and keeps selection', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tab(tester, 'Photos (2)');
      expect(find.textContaining('Content date'), findsWidgets);
      await toggleCard(tester, 'cam.jpg');
      expect(find.text('1 selected · 2 items'), findsOneWidget);
      await showInFolderFor(tester, 'cam.jpg');
      expect(find.text('Located in this folder'), findsOneWidget);
      expect(find.text('1 selected · 2 items'), findsOneWidget);
      await tab(tester, 'Photos (2)');
      expect(find.text('1 selected · 2 items'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('shows in folder from Videos view', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tab(tester, 'Videos (1)');
      await showInFolderFor(tester, 'clip.mp4');
      expect(find.text('Located in this folder'), findsOneWidget);
      expect(find.text('Internal / Camera'), findsOneWidget);
      expect(find.text('0 selected · 2 items'), findsOneWidget);
      expect(find.text('clip.mp4'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('hides show in folder inside the Folders view', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await tab(tester, 'Folders (4)');
      await tester.tap(find.text('Internal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Camera'));
      await tester.pumpAndSettle();
      expect(find.text('cam.jpg'), findsOneWidget);
      expect(find.byTooltip('Media actions'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('disables show in folder when the source folder is unavailable', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(
              provider: GalleryProvider(const [
                UsbMedia(
                  id: 'no-folder',
                  name: 'no-folder.jpg',
                  size: 1,
                  video: false,
                ),
              ]),
            ),
          ),
        ),
      );
      await waitFor(tester, find.text('no-folder.jpg'));
      final card = find
          .ancestor(of: find.text('no-folder.jpg'), matching: find.byType(Card))
          .first;
      await tester.tap(
        find.descendant(of: card, matching: find.byTooltip('Media actions')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Source folder unavailable'), findsOneWidget);
      final unavailable = find.ancestor(
        of: find.text('Source folder unavailable'),
        matching: find.byType(PopupMenuItem<String>),
      );
      expect(unavailable, findsOneWidget);
      expect(
        tester.widget<PopupMenuItem<String>>(unavailable).enabled,
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Located in this folder'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('preserves hidden selection and filters after show in folder', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: GalleryProvider(sample)),
          ),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      await toggleCard(tester, 'cam.jpg');
      await tab(tester, 'Screenshots (1)');
      await toggleCard(tester, 'shot.png');
      expect(find.text('2 selected · 1 item'), findsOneWidget);
      await tab(tester, 'All (3)');
      expect(find.text('2 selected · 3 items'), findsOneWidget);

      await tester.tap(find.byTooltip('Media origin filters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Screenshots and screen recordings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('shot.png'), findsNothing);
      expect(find.text('2 selected · 2 items'), findsOneWidget);

      await showInFolderFor(tester, 'cam.jpg');
      expect(find.text('Located in this folder'), findsOneWidget);
      expect(find.text('2 selected · 2 items'), findsOneWidget);
      await tab(tester, 'All (3)');
      expect(find.text('shot.png'), findsNothing);
      expect(find.text('2 selected · 2 items'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('shows in folder for an iPhone source folder', (tester) async {
    await tester.runAsync(() async {
      const iphone = UsbDevice(
        id: 'iphone-device',
        name: 'iPhone',
        manufacturer: 'Apple',
      );
      const folders = [
        UsbFolder(id: 'apple-root', name: 'Internal Storage'),
        UsbFolder(id: 'apple-dcim', name: 'DCIM'),
        UsbFolder(id: 'apple-100', name: '100APPLE'),
      ];
      final media = UsbMedia(
        id: 'apple-photo',
        name: 'IMG_0001.HEIC',
        size: 1,
        video: false,
        folders: folders,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(
              provider: DeviceGalleryProvider([media], iphone),
            ),
          ),
        ),
      );
      await waitFor(tester, find.text('IMG_0001.HEIC'));
      await tab(tester, 'Photos (1)');
      await showInFolderFor(tester, 'IMG_0001.HEIC');
      expect(find.text('Located in this folder'), findsOneWidget);
      expect(find.text('Internal Storage / DCIM / 100APPLE'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('handles a disconnected device without folder navigation', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = MutableGalleryProvider(sample);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('cam.jpg'));
      provider.available = [];
      await tester.tap(find.byTooltip('Refresh devices'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Connect your phone with a USB cable'), findsOneWidget);
      expect(find.text('Located in this folder'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('shows filename-detected screenshots and stable tab counts', (
    tester,
  ) async {
    await tester.runAsync(() async {
      const telegram = UsbFolder(id: 'telegram', name: 'Telegram Files');
      const screenshotName =
          'Screenshot_2024-07-15-00-59-33-743_com.miui.notes.jpg';
      final items = [
        UsbMedia(
          id: 'telegram-shot',
          name: screenshotName,
          size: 1,
          video: false,
          folders: const [root, telegram],
        ),
        UsbMedia(
          id: 'regular-photo',
          name: 'IMG_0001.jpg',
          size: 1,
          video: false,
          folders: const [root, telegram],
        ),
        UsbMedia(
          id: 'clip',
          name: 'clip.mp4',
          size: 1,
          video: true,
          folders: const [root, telegram],
        ),
      ];
      final provider = GalleryProvider(items);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text(screenshotName));
      expect(find.text('Screenshots (1)'), findsOneWidget);
      await tab(tester, 'Screenshots (1)');
      expect(find.text(screenshotName), findsOneWidget);
      expect(find.text('IMG_0001.jpg'), findsNothing);
      await tab(tester, 'Photos (2)');
      expect(find.text(screenshotName), findsOneWidget);
      expect(find.text('IMG_0001.jpg'), findsOneWidget);
      expect(find.text('clip.mp4'), findsNothing);
      await tab(tester, 'All (3)');

      await tester.tap(find.text('Reload media'));
      for (
        var i = 0;
        i < 150 &&
            (provider.enumerations < 2 ||
                find.text('All (3)').evaluate().isEmpty);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      await tab(tester, 'Screenshots (1)');
      expect(find.text(screenshotName), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('offers filter reset when screenshots are hidden by origins', (
    tester,
  ) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({'appearance.language': 'en'});
      final settings = AppearanceSettings();
      await settings.load();
      await settings.setMediaOrigins({
        MediaOrigin.camera,
        MediaOrigin.downloaded,
        MediaOrigin.unknown,
      });
      const telegram = UsbFolder(id: 'telegram', name: 'Telegram Files');
      const screenshotName = 'Screenshot_2024-08-01.png';
      final provider = GalleryProvider([
        UsbMedia(
          id: 'shot',
          name: screenshotName,
          size: 1,
          video: false,
          folders: const [root, telegram],
        ),
        UsbMedia(
          id: 'photo',
          name: 'photo.jpg',
          size: 1,
          video: false,
          folders: const [root, telegram],
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UsbImportScreen(provider: provider, settings: settings),
          ),
        ),
      );
      await waitFor(tester, find.text('Screenshots (1)'));
      await tab(tester, 'Screenshots (1)');
      expect(
        find.text('No media matches the selected filters.'),
        findsOneWidget,
      );
      expect(find.text('Reset filters'), findsOneWidget);
      await tester.tap(find.text('Reset filters'));
      await tester.pumpAndSettle();
      expect(find.text(screenshotName), findsOneWidget);
      expect(settings.mediaOrigins, MediaOrigin.values.toSet());
      settings.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('card controls stay visible on bright and dark thumbnails', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (final color in [Colors.white, Colors.black]) {
        final bytes = await onePixelPng(color);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(
                provider: ThumbnailGalleryProvider([sample.first], bytes),
              ),
            ),
          ),
        );
        await waitFor(tester, find.text('cam.jpg'));
        await tester.pumpAndSettle();
        final card = find
            .ancestor(of: find.text('cam.jpg'), matching: find.byType(Card))
            .first;
        final select = find.descendant(
          of: card,
          matching: find.byKey(const ValueKey('media-select-control')),
        );
        final actions = find.descendant(
          of: card,
          matching: find.byKey(const ValueKey('media-actions-control')),
        );
        expect(select, findsOneWidget);
        expect(actions, findsOneWidget);

        final selectDecoration =
            tester.widget<Container>(select).decoration! as BoxDecoration;
        final actionsDecoration =
            tester.widget<Container>(actions).decoration! as BoxDecoration;
        for (final decoration in [selectDecoration, actionsDecoration]) {
          expect(decoration.color, Colors.black.withValues(alpha: .58));
          expect(decoration.borderRadius, BorderRadius.circular(8));
          expect(decoration.boxShadow, isNotEmpty);
        }
        final icon = tester.widget<Icon>(
          find.descendant(of: actions, matching: find.byType(Icon)),
        );
        expect(icon.color, Colors.white);

        final checkbox = tester.widget<Checkbox>(
          find.descendant(of: card, matching: find.byType(Checkbox)),
        );
        expect(checkbox.value, isFalse);
        expect(checkbox.checkColor, Colors.black);
        expect(find.byTooltip('Select item'), findsOneWidget);

        await tester.tap(select);
        await tester.pump();
        final selected = tester.widget<Checkbox>(
          find.descendant(of: card, matching: find.byType(Checkbox)),
        );
        expect(selected.value, isTrue);
        expect(
          selected.fillColor!.resolve({WidgetState.selected}),
          Colors.white,
        );
        expect(find.byTooltip('Deselect item'), findsOneWidget);

        await tester.tap(actions);
        await tester.pumpAndSettle();
        expect(find.text('Show in folder'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
