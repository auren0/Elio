import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:elio/core/settings/appearance_settings.dart';
import 'package:elio/core/usb/external_media_launcher.dart';
import 'package:elio/core/usb/external_media_staging.dart';
import 'package:elio/core/usb/heic_media.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/external_heic_dialog.dart';
import 'package:elio/features/usb/media_viewer.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const testDevice = UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Test');

class StagingProvider implements UsbMediaProvider {
  StagingProvider(this.content, {this.items = const []});
  final List<int> content;
  final List<UsbMedia> items;
  int reads = 0;
  Object? readError;
  StreamController<List<int>>? controller;

  @override
  Future<List<UsbDevice>> devices() async => [testDevice];

  @override
  Stream<UsbMedia> media(UsbDevice device) => Stream.fromIterable(items);

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) {
    reads++;
    if (readError != null) return Stream.error(readError!);
    final current = controller;
    return current == null ? Stream.value(content) : current.stream;
  }
}

class RecordingLauncher implements ExternalMediaLauncher {
  final opened = <File>[];
  ExternalLaunchException? error;

  @override
  Future<void> open(File file) async {
    opened.add(file);
    final failure = error;
    if (failure != null) throw failure;
  }
}

Future<Uint8List> supportedFixture() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xff127ac4), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(4, 6);
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

class NavigationProvider extends StagingProvider {
  NavigationProvider(this.supported) : super([1, 2, 3, 4]);
  final Uint8List supported;
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      item.id == 'supported'
      ? Stream.value(supported)
      : super.original(device, item);
}

Future<void> waitFor(
  WidgetTester tester,
  Finder finder, {
  int attempts = 250,
}) async {
  for (var i = 0; i < attempts && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

Future<AppearanceSettings> settingsWith(bool enabled) async {
  SharedPreferences.setMockInitialValues({'appearance.language': 'en'});
  final settings = AppearanceSettings();
  await settings.load();
  await settings.setOpenHeicExternally(enabled);
  return settings;
}

Future<Directory> tempRoot() =>
    Directory.systemTemp.createTemp('elio_external_test_');

Future<void> removeTempRoot(Directory root) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await root.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt >= 20) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  test('same-size cache corruption is restaged rather than reused', () async {
    const item = UsbMedia(
      id: 'digest',
      name: 'image.heic',
      size: 4,
      video: false,
    );
    final root = await tempRoot();
    final provider = StagingProvider([1, 2, 3, 4]);
    try {
      final first = await ExternalMediaStager(
        provider,
        testDevice,
        item,
        root: root,
      ).stage();
      await first.file.writeAsBytes([4, 3, 2, 1]);
      final next = await ExternalMediaStager(
        provider,
        testDevice,
        item,
        root: root,
      ).stage();
      expect(await next.file.readAsBytes(), [1, 2, 3, 4]);
      expect(provider.reads, 2);
    } finally {
      await removeTempRoot(root);
    }
  });
  test(
    'cache replacement preserves unrelated files in a marked directory',
    () async {
      const item = UsbMedia(
        id: 'foreign',
        name: 'image.heic',
        size: 4,
        video: false,
      );
      final root = await tempRoot();
      final provider = StagingProvider([1, 2, 3, 4]);
      try {
        final first = await ExternalMediaStager(
          provider,
          testDevice,
          item,
          root: root,
        ).stage();
        final note = File('${first.directory.path}/notes.txt')
          ..writeAsStringSync('keep');
        await first.file.writeAsBytes([4, 3, 2, 1]);
        final next = await ExternalMediaStager(
          provider,
          testDevice,
          item,
          root: root,
        ).stage();
        expect(next.directory.path, isNot(first.directory.path));
        expect(await note.readAsString(), 'keep');
      } finally {
        await removeTempRoot(root);
      }
    },
  );
  test('external fallback copies a completed local original without another USB read', () async {
    const item = UsbMedia(
      id: 'local',
      name: 'image.heic',
      size: 4,
      video: false,
    );
    final root = await tempRoot();
    final provider = StagingProvider([])
      ..readError = StateError('USB must not be used');
    try {
      final original = File('${root.path}/viewer.heic');
      await original.writeAsBytes([1, 2, 3, 4]);
      final staged = await ExternalMediaStager(
        provider,
        testDevice,
        item,
        root: root,
        localOriginal: original,
      ).stage();
      expect(await staged.file.readAsBytes(), [1, 2, 3, 4]);
      expect(provider.reads, 0);
      await original.writeAsBytes([1]);
      const other = UsbMedia(
        id: 'other',
        name: 'image.heic',
        size: 4,
        video: false,
      );
      await expectLater(
        ExternalMediaStager(
          provider,
          testDevice,
          other,
          root: root,
          localOriginal: original,
        ).stage(),
        throwsA(isA<ExternalStageException>()),
      );
      expect(provider.reads, 0);
    } finally {
      await removeTempRoot(root);
    }
  });
  test(
    'large and incomplete originals never become ready external files',
    () async {
      final root = await tempRoot();
      final provider = StagingProvider([1, 2, 3, 4]);
      try {
        const tooLarge = UsbMedia(
          id: 'large',
          name: 'image.heic',
          size: 1024,
          video: false,
        );
        await expectLater(
          ExternalMediaStager(
            provider,
            testDevice,
            tooLarge,
            root: root,
            maxBytes: 100,
          ).stage(),
          throwsA(
            predicate(
              (e) =>
                  e is ExternalStageException &&
                  e.kind == ExternalStageFailure.tooLarge,
            ),
          ),
        );
        expect(provider.reads, 0);
        for (final size in [3, 5]) {
          final item = UsbMedia(
            id: '$size',
            name: 'image.heic',
            size: size,
            video: false,
          );
          await expectLater(
            ExternalMediaStager(provider, testDevice, item, root: root).stage(),
            throwsA(
              predicate(
                (e) =>
                    e is ExternalStageException &&
                    e.kind == ExternalStageFailure.incomplete,
              ),
            ),
          );
        }
        expect(await root.list().toList(), isEmpty);
      } finally {
        await removeTempRoot(root);
      }
    },
  );
  testWidgets(
    'decode failure offers existing external opener and preserves navigation',
    (tester) async {
      await tester.runAsync(() async {
        const item = UsbMedia(
          id: 'unsupported',
          name: 'unsupported.heic',
          size: 4,
          video: false,
        );
        final root = await tempRoot();
        final png = await supportedFixture();
        final next = UsbMedia(
          id: 'supported',
          name: 'next.png',
          size: png.length,
          video: false,
        );
        final provider = NavigationProvider(png);
        final launcher = RecordingLauncher();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: MediaViewer(
                provider: provider,
                device: testDevice,
                items: [item, next],
                initialIndex: 0,
                externalMediaLauncher: launcher,
                externalStagingRoot: root,
              ),
            ),
          );
          await waitFor(tester, find.text('Open HEIC in an external app'));
          await tester.tap(find.text('Open HEIC in an external app'));
          await waitFor(tester, find.text('Open HEIC in an external app'));
          for (var i = 0; i < 100 && launcher.opened.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
          }
          expect(launcher.opened, hasLength(1));
          expect(await launcher.opened.single.readAsBytes(), [1, 2, 3, 4]);
          expect(provider.reads, 1);
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byTooltip('Next'));
          await tester.pump();
          await waitFor(tester, find.byType(InteractiveViewer));
          expect(find.text('next.png'), findsOneWidget);
          expect(find.text('Open HEIC in an external app'), findsNothing);
          await tester.tap(find.byTooltip('Previous'));
          await tester.pump();
          await waitFor(tester, find.text('Open HEIC in an external app'));
          await tester.pumpWidget(const SizedBox());
        } finally {
          await removeTempRoot(root);
        }
      });
    },
  );
  testWidgets(
    'supported bytes in a HEIC-named fixture keep internal decoding available',
    (tester) async {
      // This is a PNG fixture, not evidence that a genuine HEIC variant decodes.
      await tester.runAsync(() async {
        final bytes = await supportedFixture();
        final item = UsbMedia(
          id: 'valid',
          name: 'fixture.heic',
          size: bytes.length,
          video: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MediaViewer(
              provider: StagingProvider(bytes),
              device: testDevice,
              items: [item],
              initialIndex: 0,
            ),
          ),
        );
        await waitFor(tester, find.byType(InteractiveViewer));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
        expect(find.text('Open HEIC in an external app'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    },
  );
  test('detects HEIC/HEIF and sanitizes external staging names', () {
    expect(isHeicMediaName('photo.HEIC'), isTrue);
    expect(isHeicMediaName('photo.heif'), isTrue);
    expect(isHeicMediaName('photo.jpg'), isFalse);
    expect(isHeicMediaName('photo.heic.jpg'), isFalse);
    const heic = UsbMedia(id: '1', name: 'photo.heic', size: 1, video: false);
    const video = UsbMedia(id: '2', name: 'clip.heic', size: 1, video: true);
    expect(isHeicMedia(heic), isTrue);
    expect(isHeicMedia(video), isFalse);

    expect(sanitizeExternalMediaName('../../evil name.HEIC'), 'evil name.heic');
    expect(sanitizeExternalMediaName(r'..\..\CON.HEIC'), 'image_CON.heic');
    expect(sanitizeExternalMediaName('no-extension'), 'no-extension.heic');
    expect(sanitizeExternalMediaName('photo.PNG'), 'photo.heic');
    final sanitized = sanitizeExternalMediaName('../../${'a' * 200}.HEIF');
    expect(sanitized.endsWith('.heif'), isTrue);
    expect(sanitized.length, lessThanOrEqualTo(70));
    expect(sanitized, isNot(contains('/')));
    expect(sanitized, isNot(contains(r'\')));
  });

  test(
    'stages original bytes atomically and reuses a completed copy',
    () async {
      final content = List<int>.generate(2048, (index) => index % 251);
      final item = UsbMedia(
        id: 'heic-1',
        name: '../../evil.HEIC',
        size: content.length,
        video: false,
      );
      final provider = StagingProvider(content);
      final root = await tempRoot();
      try {
        final first = await ExternalMediaStager(
          provider,
          testDevice,
          item,
          root: root,
        ).stage();
        expect(first.file.path, startsWith(root.path));
        expect(first.file.uri.pathSegments.last, 'evil.heic');
        expect(first.file.path, isNot(contains('..')));
        expect(await first.file.readAsBytes(), content);
        expect(
          await root
              .list(recursive: true)
              .where((entry) => entry.path.endsWith('.partial'))
              .toList(),
          isEmpty,
        );

        final second = await ExternalMediaStager(
          provider,
          testDevice,
          item,
          root: root,
        ).stage();
        expect(second.file.path, first.file.path);
        expect(provider.reads, 1);
      } finally {
        await removeTempRoot(root);
      }
    },
  );

  test('reports USB read failures and removes incomplete staging', () async {
    final item = const UsbMedia(
      id: 'heic-2',
      name: 'photo.heic',
      size: 4,
      video: false,
    );
    final provider = StagingProvider([])
      ..readError = const FileSystemException('Disconnected');
    final root = await tempRoot();
    try {
      await expectLater(
        ExternalMediaStager(provider, testDevice, item, root: root).stage(),
        throwsA(
          predicate(
            (error) =>
                error is ExternalStageException &&
                error.kind == ExternalStageFailure.readFailed,
          ),
        ),
      );
      expect(
        await root
            .list(recursive: true)
            .where((entry) => entry.path.endsWith('.heic'))
            .toList(),
        isEmpty,
      );
    } finally {
      await removeTempRoot(root);
    }
  });

  test('cancellation removes the partial staging file', () async {
    final item = const UsbMedia(
      id: 'heic-3',
      name: 'photo.heic',
      size: 100,
      video: false,
    );
    final controller = StreamController<List<int>>();
    final provider = StagingProvider([], items: const [])
      ..controller = controller;
    final root = await tempRoot();
    try {
      final started = Completer<void>();
      final stager = ExternalMediaStager(
        provider,
        testDevice,
        item,
        root: root,
      );
      final operation = stager.stage(
        onProgress: (_, _) {
          if (!started.isCompleted) started.complete();
        },
      );
      controller.add([1, 2, 3, 4]);
      await started.future.timeout(const Duration(seconds: 5));
      stager.cancel();
      await expectLater(
        operation,
        throwsA(
          predicate(
            (error) =>
                error is ExternalStageException &&
                error.kind == ExternalStageFailure.cancelled,
          ),
        ),
      );
      await controller.close();
      expect(
        await root
            .list(recursive: true)
            .where((entry) => entry.path.endsWith('.heic'))
            .toList(),
        isEmpty,
      );
    } finally {
      await removeTempRoot(root);
    }
  });

  test('classifies disk-full write errors', () {
    expect(
      classifyExternalStageWriteError(
        FileSystemException('', '', const OSError('disk full', 112)),
      ),
      ExternalStageFailure.diskFull,
    );
    expect(
      classifyExternalStageWriteError(
        FileSystemException('', '', const OSError('disk full', 28)),
      ),
      ExternalStageFailure.diskFull,
    );
    expect(
      classifyExternalStageWriteError(const FileSystemException('other')),
      ExternalStageFailure.stagingFailed,
    );
  });

  test('cleans only stale unlocked Elio stages', () async {
    final root = await tempRoot();
    final now = DateTime(2026, 11, 11, 12);
    RandomAccessFile? lockedHandle;
    Future<Directory> createStage(
      String id, {
      required DateTime modified,
      bool locked = false,
      bool extraFile = false,
    }) async {
      final directory = Directory('${root.path}${Platform.pathSeparator}$id');
      await directory.create();
      final marker = File(
        '${directory.path}${Platform.pathSeparator}.elio-owner',
      );
      await marker.writeAsString(
        'Elio external viewer staging v1',
        flush: true,
      );
      await marker.setLastModified(modified);
      await File('${directory.path}${Platform.pathSeparator}photo.heic')
          .writeAsBytes([1, 2, 3]);
      if (extraFile) {
        await File('${directory.path}${Platform.pathSeparator}notes.txt')
            .writeAsString('keep me');
      }
      if (locked) {
        lockedHandle = await marker.open(mode: FileMode.append);
        await lockedHandle!.lock(FileLock.exclusive);
      }
      return directory;
    }

    try {
      final stale = await createStage(
        'external_${'a' * 64}',
        modified: now.subtract(const Duration(days: 2)),
      );
      final recent = await createStage('external_${'b' * 64}', modified: now);
      final locked = await createStage(
        'external_${'c' * 64}',
        modified: now.subtract(const Duration(days: 2)),
        locked: true,
      );
      final foreign = await createStage(
        'external_${'d' * 64}',
        modified: now.subtract(const Duration(days: 2)),
        extraFile: true,
      );
      final unrelated = await createStage(
        'unrelated',
        modified: now.subtract(const Duration(days: 2)),
      );

      await cleanupStaleExternalStages(root, now: now);
      expect(await stale.exists(), isFalse);
      expect(await recent.exists(), isTrue);
      expect(await locked.exists(), isTrue);
      expect(await foreign.exists(), isTrue);
      expect(await unrelated.exists(), isTrue);
      await lockedHandle?.unlock();
      await lockedHandle?.close();
      lockedHandle = null;
    } finally {
      await lockedHandle?.close();
      await removeTempRoot(root);
    }
  });

  test('maps shell association and launch failures', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final file = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}photo.heic',
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        WindowsExternalMediaLauncher.channel,
        null,
      ),
    );
    messenger.setMockMethodCallHandler(WindowsExternalMediaLauncher.channel, (
      call,
    ) async {
      expect(call.method, 'open');
      expect(call.arguments, file.path);
      throw PlatformException(code: 'no_association');
    });
    await expectLater(
      const WindowsExternalMediaLauncher().open(file),
      throwsA(
        predicate(
          (error) =>
              error is ExternalLaunchException &&
              error.kind == ExternalLaunchFailure.associationMissing,
        ),
      ),
    );

    messenger.setMockMethodCallHandler(
      WindowsExternalMediaLauncher.channel,
      (call) async => throw PlatformException(code: 'launch_failed'),
    );
    await expectLater(
      const WindowsExternalMediaLauncher().open(file),
      throwsA(
        predicate(
          (error) =>
              error is ExternalLaunchException &&
              error.kind == ExternalLaunchFailure.failed,
        ),
      ),
    );

    messenger.setMockMethodCallHandler(
      WindowsExternalMediaLauncher.channel,
      (call) async => null,
    );
    await const WindowsExternalMediaLauncher().open(file);
  });

  testWidgets('routes HEIC to the external launcher when enabled', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final content = List<int>.generate(64, (index) => index);
      final item = UsbMedia(
        id: 'heic-ui',
        name: 'image.HEIC',
        size: content.length,
        video: false,
      );
      final provider = StagingProvider(content, items: [item]);
      final launcher = RecordingLauncher();
      final root = await tempRoot();
      final settings = await settingsWith(true);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(
                provider: provider,
                settings: settings,
                externalMediaLauncher: launcher,
                externalStagingRoot: root,
              ),
            ),
          ),
        );
        await waitFor(tester, find.text('image.HEIC'));
        final card = find
            .ancestor(of: find.text('image.HEIC'), matching: find.byType(Card))
            .first;
        await tester.ensureVisible(card);
        await tester.pump();
        await tester.tapAt(tester.getCenter(card));
        for (var i = 0; i < 250 && launcher.opened.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        expect(launcher.opened, hasLength(1));
        expect(await launcher.opened.single.readAsBytes(), content);
        await tester.pumpAndSettle();
        expect(find.byType(MediaViewer), findsNothing);
        expect(find.byType(ExternalHeicOpenDialog), findsNothing);
        await tester.pumpWidget(const SizedBox());
      } finally {
        settings.dispose();
        await removeTempRoot(root);
      }
    });
  });

  testWidgets('keeps HEIC in the internal viewer when disabled', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final content = List<int>.generate(16, (index) => index);
      final item = UsbMedia(
        id: 'heic-internal',
        name: 'image.heic',
        size: content.length,
        video: false,
      );
      final provider = StagingProvider(content, items: [item]);
      final launcher = RecordingLauncher();
      final root = await tempRoot();
      final settings = await settingsWith(false);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(
                provider: provider,
                settings: settings,
                externalMediaLauncher: launcher,
                externalStagingRoot: root,
              ),
            ),
          ),
        );
        await waitFor(tester, find.text('image.heic'));
        final card = find
            .ancestor(of: find.text('image.heic'), matching: find.byType(Card))
            .first;
        await tester.ensureVisible(card);
        await tester.pump();
        await tester.tapAt(tester.getCenter(card));
        await waitFor(tester, find.byType(MediaViewer));
        expect(launcher.opened, isEmpty);
        await tester.pumpWidget(const SizedBox());
      } finally {
        settings.dispose();
        await removeTempRoot(root);
      }
    });
  });

  testWidgets(
    'keeps JPEG in the internal viewer when external HEIC is enabled',
    (tester) async {
      await tester.runAsync(() async {
        final content = List<int>.generate(16, (index) => index);
        final item = UsbMedia(
          id: 'jpeg-internal',
          name: 'image.jpg',
          size: content.length,
          video: false,
        );
        final provider = StagingProvider(content, items: [item]);
        final launcher = RecordingLauncher();
        final root = await tempRoot();
        final settings = await settingsWith(true);
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: UsbImportScreen(
                  provider: provider,
                  settings: settings,
                  externalMediaLauncher: launcher,
                  externalStagingRoot: root,
                ),
              ),
            ),
          );
          await waitFor(tester, find.text('image.jpg'));
          final card = find
              .ancestor(of: find.text('image.jpg'), matching: find.byType(Card))
              .first;
          await tester.ensureVisible(card);
          await tester.pump();
          await tester.tapAt(tester.getCenter(card));
          await waitFor(tester, find.byType(MediaViewer));
          expect(launcher.opened, isEmpty);
          await tester.pumpWidget(const SizedBox());
        } finally {
          settings.dispose();
          await removeTempRoot(root);
        }
      });
    },
  );

  testWidgets('shows an actionable error when no HEIC association exists', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final content = List<int>.generate(16, (index) => index);
      final item = UsbMedia(
        id: 'heic-no-assoc',
        name: 'image.heic',
        size: content.length,
        video: false,
      );
      final provider = StagingProvider(content, items: [item]);
      final launcher = RecordingLauncher()
        ..error = const ExternalLaunchException(
          ExternalLaunchFailure.associationMissing,
          'missing',
        );
      final root = await tempRoot();
      final settings = await settingsWith(true);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(
                provider: provider,
                settings: settings,
                externalMediaLauncher: launcher,
                externalStagingRoot: root,
              ),
            ),
          ),
        );
        await waitFor(tester, find.text('image.heic'));
        final card = find
            .ancestor(of: find.text('image.heic'), matching: find.byType(Card))
            .first;
        await tester.ensureVisible(card);
        await tester.pump();
        await tester.tapAt(tester.getCenter(card));
        await waitFor(
          tester,
          find.textContaining('Windows could not open this HEIC file'),
        );
        expect(find.text('Close'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await tester.pumpWidget(const SizedBox());
      } finally {
        settings.dispose();
        await removeTempRoot(root);
      }
    });
  });

  testWidgets('shows progress and cancels before launching the external app', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final controller = StreamController<List<int>>();
      final item = const UsbMedia(
        id: 'heic-cancel-ui',
        name: 'image.heic',
        size: 100,
        video: false,
      );
      final provider = StagingProvider([], items: [item])
        ..controller = controller;
      final launcher = RecordingLauncher();
      final root = await tempRoot();
      final settings = await settingsWith(true);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(
                provider: provider,
                settings: settings,
                externalMediaLauncher: launcher,
                externalStagingRoot: root,
              ),
            ),
          ),
        );
        await waitFor(tester, find.text('image.heic'));
        final card = find
            .ancestor(of: find.text('image.heic'), matching: find.byType(Card))
            .first;
        await tester.ensureVisible(card);
        await tester.pump();
        await tester.tapAt(tester.getCenter(card));
        await waitFor(
          tester,
          find.descendant(
            of: find.byType(ExternalHeicOpenDialog),
            matching: find.byType(LinearProgressIndicator),
          ),
        );
        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(ExternalHeicOpenDialog), findsNothing);
        expect(launcher.opened, isEmpty);
        unawaited(controller.close());
        await tester.pumpWidget(const SizedBox());
      } finally {
        settings.dispose();
        await removeTempRoot(root);
      }
    });
  });
}
