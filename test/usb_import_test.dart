import 'dart:async';
import 'dart:io';

import 'package:elio/core/usb/copy_history.dart';
import 'package:elio/core/usb/usb_importer.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const device = UsbDevice(id: 'phone', name: 'Test phone', manufacturer: 'Test');
const photo = UsbMedia(id: 'one', name: 'photo.jpg', size: 4, video: false);
const video = UsbMedia(id: 'two', name: 'clip.mp4', size: 3, video: true);

class FakeProvider implements UsbMediaProvider {
  List<UsbDevice> available = [device];
  List<UsbMedia> entries = [photo, video];
  final data = <String, List<int>>{
    'one': [1, 2, 3, 4],
    'two': [7, 8, 9],
  };
  Stream<List<int>> Function(UsbMedia)? read;
  Object? mediaError;
  int deviceScans = 0;
  @override
  Future<List<UsbDevice>> devices() async {
    deviceScans++;
    return available;
  }

  @override
  Stream<UsbMedia> media(UsbDevice device) async* {
    yield* Stream.fromIterable(entries);
    if (mediaError != null) throw mediaError!;
  }

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      read?.call(item) ?? Stream.fromIterable([data[item.id]!]);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;
}

class FolderPicker extends picker.FilePickerPlatform {
  FolderPicker(this.path);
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

void main() {
  late Directory directory;
  setUp(
    () async =>
        directory = await Directory.systemTemp.createTemp('elio_usb_test_'),
  );
  tearDown(() async => directory.delete(recursive: true));

  test(
    'streams selected originals, verifies bytes, and never overwrites',
    () async {
      final original = File('${directory.path}/photo.jpg');
      await original.writeAsString('existing');
      final progress = <int>[];
      final files = await UsbImporter(FakeProvider()).import(
        device: device,
        items: [photo, video],
        destination: directory,
        cancellation: UsbImportCancellation(),
        onProgress: (bytes, _, _, _) => progress.add(bytes),
      );
      expect(await original.readAsString(), 'existing');
      expect(files.map((f) => f.uri.pathSegments.last), [
        'photo (1).jpg',
        'clip.mp4',
      ]);
      expect(await files[0].readAsBytes(), [1, 2, 3, 4]);
      expect(await files[1].readAsBytes(), [7, 8, 9]);
      expect(progress.last, 7);
    },
  );

  test('keeps the modification time provided by the phone', () async {
    final modified = DateTime(2023, 5, 6, 12, 34, 56);
    final item = UsbMedia(
      id: photo.id,
      name: photo.name,
      size: photo.size,
      video: false,
      modified: modified,
    );
    final files = await UsbImporter(FakeProvider()).import(
      device: device,
      items: [item],
      destination: directory,
      cancellation: UsbImportCancellation(),
    );
    expect(await files.single.lastModified(), modified);
  });

  test('a changed independent source read rejects the copy', () async {
    var reads = 0;
    final provider = FakeProvider()
      ..read = (_) => Stream.value(++reads == 1 ? [1, 2, 3, 4] : [4, 3, 2, 1]);
    await expectLater(
      UsbImporter(provider).copyOne(
        device: device,
        item: photo,
        destination: directory,
        cancellation: UsbImportCancellation(),
      ),
      throwsFormatException,
    );
    expect(reads, 2);
    expect(await directory.list().toList(), isEmpty);
  });

  test('an unavailable second read is reported as completion-only', () async {
    var reads = 0;
    final provider = FakeProvider()
      ..read = (_) => ++reads == 1
          ? Stream.value([1, 2, 3, 4])
          : Stream.error(const FileSystemException('disconnected'));
    final result = await UsbImporter(provider).copyOne(
      device: device,
      item: photo,
      destination: directory,
      cancellation: UsbImportCancellation(),
    );
    expect(result.sourceVerified, isFalse);
    expect(await result.file.readAsBytes(), [1, 2, 3, 4]);
  });

  test(
    'no final filename is visible until the source has been rechecked',
    () async {
      final secondRead = Completer<void>();
      final resume = Completer<void>();
      var reads = 0;
      final provider = FakeProvider()
        ..read = (_) async* {
          if (++reads == 2) {
            secondRead.complete();
            await resume.future;
          }
          yield [1, 2, 3, 4];
        };
      final operation = UsbImporter(provider).copyOne(
        device: device,
        item: photo,
        destination: directory,
        cancellation: UsbImportCancellation(),
      );
      await secondRead.future;
      expect(await File('${directory.path}/photo.jpg').exists(), isFalse);
      await File('${directory.path}/photo.jpg')
          .writeAsString('another process');
      resume.complete();
      final result = await operation;
      expect(result.sourceVerified, isTrue);
      expect(result.file.path, endsWith('photo (1).jpg'));
      expect(
        await File('${directory.path}/photo.jpg').readAsString(),
        'another process',
      );
    },
  );

  test('Windows WPD helper runs and reports device errors', () async {
    final executable = File('build/windows/x64/runner/Debug/elio_wpd.exe')
        .absolute;
    if (!Platform.isWindows || !await executable.exists()) return;
    final provider = WindowsUsbMediaProvider(executable: executable.path);
    await provider.devices();
    const invalid = UsbDevice(id: 'invalid', name: 'invalid', manufacturer: '');
    await expectLater(
      provider.media(invalid).toList(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('removes incomplete files and reports device read errors', () async {
    final provider = FakeProvider()..data['one'] = [1, 2];
    await expectLater(
      UsbImporter(provider).import(
        device: device,
        items: [photo],
        destination: directory,
        cancellation: UsbImportCancellation(),
      ),
      throwsFormatException,
    );
    expect(await directory.list().toList(), isEmpty);
    provider.read = (_) =>
        Stream.error(const FileSystemException('disconnected'));
    await expectLater(
      UsbImporter(provider).import(
        device: device,
        items: [photo],
        destination: directory,
        cancellation: UsbImportCancellation(),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await directory.list().toList(), isEmpty);
    provider.read = (_) =>
        throw const FileSystemException('device unavailable');
    await expectLater(
      UsbImporter(provider).import(
        device: device,
        items: [photo],
        destination: directory,
        cancellation: UsbImportCancellation(),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await directory.list().toList(), isEmpty);
  });

  test('a later device error keeps already verified imports', () async {
    final provider = FakeProvider()
      ..read = (item) => item.id == photo.id
          ? Stream.value([1, 2, 3, 4])
          : Stream.error(const FileSystemException('disconnected'));
    await expectLater(
      UsbImporter(provider).import(
        device: device,
        items: [photo, video],
        destination: directory,
        cancellation: UsbImportCancellation(),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File('${directory.path}/photo.jpg').readAsBytes(), [
      1,
      2,
      3,
      4,
    ]);
    expect(await File('${directory.path}/clip.mp4').exists(), isFalse);
  });

  test(
    'rejects unsafe names and unknown sizes before creating files',
    () async {
      for (final item in [
        const UsbMedia(id: 'bad', name: '../bad.jpg', size: 1, video: false),
        const UsbMedia(id: 'unknown', name: 'x.jpg', size: null, video: false),
      ]) {
        await expectLater(
          UsbImporter(FakeProvider()).import(
            device: device,
            items: [item],
            destination: directory,
            cancellation: UsbImportCancellation(),
          ),
          throwsFormatException,
        );
      }
      expect(await directory.list().toList(), isEmpty);
    },
  );

  test(
    'cancellation interrupts a stalled read and removes the partial file',
    () async {
      final started = Completer<void>();
      final controller = StreamController<List<int>>(
        onListen: () => started.complete(),
      );
      final provider = FakeProvider()..read = (_) => controller.stream;
      final cancellation = UsbImportCancellation();
      final operation = UsbImporter(provider).import(
        device: device,
        items: [photo],
        destination: directory,
        cancellation: cancellation,
      );
      final failure = expectLater(
        operation,
        throwsA(isA<UsbImportCancelled>()),
      );
      await started.future;
      controller.add([1, 2]);
      cancellation.cancel();
      await failure.timeout(const Duration(seconds: 5));
      expect(await directory.list().toList(), isEmpty);
      await controller.close();
    },
  );

  testWidgets(
    'shows media, imports only selected files, and handles disconnect',
    (tester) async {
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({});
        final oldPicker = picker.FilePickerPlatform.instance;
        picker.FilePickerPlatform.instance = FolderPicker(directory.path);
        final provider = FakeProvider();
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: UsbImportScreen(provider: provider)),
            ),
          );
          for (
            var i = 0;
            i < 100 && find.text('photo.jpg').evaluate().isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          expect(find.text('Test phone'), findsOneWidget);
          expect(find.text('photo.jpg'), findsOneWidget);
          expect(find.text('clip.mp4'), findsOneWidget);
          await tester.tap(find.byTooltip('More actions'));
          await tester.pumpAndSettle();
          expect(find.textContaining('Move is unavailable'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('photo.jpg'));
          await tester.pump();
          await tester.tap(find.text('photo.jpg'));
          await tester.pump();
          expect(find.text('1 selected · 2 items'), findsOneWidget);
          await tester.tap(find.text('Choose folder'));
          await tester.pump();
          await tester.tap(find.text('Copy'));
          for (
            var i = 0;
            i < 100 &&
                find
                    .textContaining('Copy finished. See results below.')
                    .evaluate()
                    .isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          expect(await File('${directory.path}/photo.jpg').readAsBytes(), [
            1,
            2,
            3,
            4,
          ]);
          expect(await File('${directory.path}/clip.mp4').exists(), isFalse);
          final history = await CopyHistoryStore().load();
          expect(history, hasLength(1));
          expect(history.single.fileName, 'photo.jpg');
          expect(history.single.sourceObjectId, 'one');
          expect(history.single.deviceId, device.id);
          expect(history.single.verified, isTrue);
          expect(history.single.sourceSha256, isNotNull);
          provider.available = [];
          await tester.tap(find.byTooltip('Refresh devices'));
          await tester.pump();
          await tester.pump();
          expect(
            find.text('Connect your phone with a USB cable'),
            findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox());
        } finally {
          picker.FilePickerPlatform.instance = oldPicker;
        }
      });
    },
  );

  testWidgets('service files are hidden until the user shows them', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final provider = FakeProvider()
      ..entries = [
        photo,
        const UsbMedia(
          id: 'junk',
          name: '.2.jpg',
          size: 1,
          video: false,
          folders: [
            UsbFolder(id: 's', name: 'Internal storage'),
            UsbFolder(id: 'g', name: '.gs_fs0'),
          ],
        ),
      ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UsbImportScreen(provider: provider)),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('.2.jpg'), findsNothing);
    expect(find.text('Service files hidden: 1'), findsOneWidget);
    // The row sits in 6 px of vertical padding above and below.
    final bar = find.byKey(const ValueKey('service-files-bar'));
    final padded = find.ancestor(of: bar, matching: find.byType(Padding)).first;
    expect(tester.getSize(padded).height - tester.getSize(bar).height, 12);
    final toggle = find.byKey(const ValueKey('toggle-service-files'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Service files shown: 1'), findsOneWidget);
    expect(find.text('.2.jpg'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('keeps accessible media visible when a scan is incomplete', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = FakeProvider()
        ..mediaError = const UsbMediaScanIncomplete(
          'Some folders are unavailable.',
        );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      for (
        var i = 0;
        i < 100 &&
            find.text('Some folders are unavailable.').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(
        find.text('Media scan stopped. Some items may be missing.'),
        findsOneWidget,
      );
      expect(find.text('photo.jpg'), findsOneWidget);
      final card = find
          .ancestor(of: find.text('photo.jpg'), matching: find.byType(Card))
          .first;
      await tester.tap(
        find.descendant(of: card, matching: find.byType(Checkbox)),
      );
      await tester.pump();
      expect(find.text('1 selected · 2 items'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('reports each outcome after a partial batch', (tester) async {
    await tester.runAsync(() async {
      final oldPicker = picker.FilePickerPlatform.instance;
      picker.FilePickerPlatform.instance = FolderPicker(directory.path);
      final provider = FakeProvider()
        ..read = (item) => item.id == photo.id
            ? Stream.value([1, 2, 3, 4])
            : Stream.error(const FileSystemException('disconnected'));
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        for (
          var i = 0;
          i < 100 && find.text('photo.jpg').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        await tester.tap(find.text('Select all'));
        await tester.tap(find.text('Choose folder'));
        await tester.pump();
        await tester.tap(find.text('Copy'));
        for (
          var i = 0;
          i < 100 &&
              find
                  .textContaining('Copy finished. See results below.')
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        await tester.tap(
          find.textContaining('Copy finished. See results below.'),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Copied and verified:'), findsOneWidget);
        expect(find.textContaining('Copy failed: clip.mp4'), findsOneWidget);
        expect(find.textContaining('Source verified: 1'), findsOneWidget);
        expect(find.textContaining('Failed: 1'), findsOneWidget);
        expect(await File('${directory.path}/photo.jpg').exists(), isTrue);
        expect(await File('${directory.path}/clip.mp4').exists(), isFalse);
        await tester.pumpWidget(const SizedBox());
      } finally {
        picker.FilePickerPlatform.instance = oldPicker;
      }
    });
  });

  testWidgets('does not scan devices during an active transfer', (
    tester,
  ) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final directory = await Directory.systemTemp.createTemp('elio_poll_');
      final oldPicker = picker.FilePickerPlatform.instance;
      picker.FilePickerPlatform.instance = FolderPicker(directory.path);
      final controller = StreamController<List<int>>();
      final provider = FakeProvider()..read = (_) => controller.stream;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(
                provider: provider,
                pollInterval: const Duration(milliseconds: 50),
              ),
            ),
          ),
        );
        for (
          var i = 0;
          i < 150 && find.text('photo.jpg').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        final card = find
            .ancestor(of: find.text('photo.jpg'), matching: find.byType(Card))
            .first;
        await tester.ensureVisible(card);
        await tester.pump();
        await tester.tap(
          find.descendant(of: card, matching: find.byType(Checkbox)),
        );
        await tester.pump();
        await tester.tap(find.text('Choose folder'));
        await tester.pump();
        await tester.tap(find.text('Copy'));
        await tester.pump();
        expect(find.text('A copy is already in progress.'), findsOneWidget);
        final scans = provider.deviceScans;
        await tester.pump(const Duration(milliseconds: 300));
        expect(provider.deviceScans, scans);

        await tester.tap(find.byTooltip('Cancel'));
        for (
          var i = 0;
          i < 100 && find.textContaining('Copy cancelled').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
        await tester.pumpWidget(const SizedBox());
      } finally {
        unawaited(controller.close());
        picker.FilePickerPlatform.instance = oldPicker;
        try {
          await directory.delete(recursive: true);
        } on FileSystemException {
          // The cancellation cleanup may still be releasing a temporary file.
        }
      }
    });
  });
}
