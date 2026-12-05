import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/media_catalog.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const live = bool.fromEnvironment('ELIO_USB_LIVE_TEST');

class _DirectoryPicker extends picker.FilePickerPlatform {
  _DirectoryPicker(this.path);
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

// Limit the UI test to the first page; all content and file bytes still come
// from the actual connected phone through the unmodified Windows provider.
class _PageProvider implements UsbMediaProvider {
  _PageProvider(this.delegate);
  final UsbMediaProvider delegate;
  @override
  Future<List<UsbDevice>> devices() => delegate.devices();
  @override
  Stream<UsbMedia> media(UsbDevice device) => delegate.media(device).take(35);
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      delegate.original(device, item);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) =>
      delegate.thumbnail(device, item);
}

void main() {
  testWidgets('connected Android media, thumbnail and UI import', skip: !live, (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = WindowsUsbMediaProvider(
        executable: File('build/windows/x64/runner/Debug/elio_wpd.exe')
            .absolute
            .path,
      );
      final devices = await provider.devices();
      final android = devices.where((device) => !device.isAppleMobile).toList();
      expect(
        android,
        hasLength(1),
        reason: 'Connect one Android phone for this test',
      );
      final device = android.single;
      final media = await provider.media(device).take(35).toList();
      expect(media, isNotEmpty, reason: 'The phone exposed no media');
      expect(
        media.any((item) => item.folders.isNotEmpty),
        isTrue,
        reason: 'The phone exposed no folder metadata',
      );
      expect(
        media.any(
          (item) =>
              item.authored != null ||
              item.created != null ||
              item.modified != null,
        ),
        isTrue,
        reason: 'The phone exposed no dates',
      );
      final catalog = MediaCatalog()..addAll(media);
      expect(catalog.view(MediaCategory.folders).folders, isNotEmpty);
      expect(
        catalog
            .view(MediaCategory.all)
            .groups
            .any((group) => group.day != null),
        isTrue,
      );
      UsbMedia? candidate;
      for (final item in media.where(
        (item) =>
            !item.video &&
            item.size != null &&
            item.size! > 0 &&
            item.size! < 10000000,
      )) {
        final thumbnail = await provider.thumbnail(device, item);
        if (thumbnail == null) continue;
        try {
          final codec = await ui.instantiateImageCodec(thumbnail);
          final frame = await codec.getNextFrame();
          expect(frame.image.width, greaterThan(0));
          expect(frame.image.height, greaterThan(0));
          frame.image.dispose();
          codec.dispose();
          candidate = item;
          break;
        } catch (_) {
          continue;
        }
      }
      expect(
        candidate,
        isNotNull,
        reason: 'The phone returned no decodable sample thumbnail',
      );
      final item = candidate!;
      final sourceHash = await sha256
          .bind(provider.original(device, item))
          .first;
      final parent = await Directory('build/usb-real-device-check')
          .create(recursive: true);
      final folder = await parent.createTemp('import_');
      final previous = picker.FilePickerPlatform.instance;
      picker.FilePickerPlatform.instance = _DirectoryPicker(
        folder.absolute.path,
      );
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UsbImportScreen(provider: _PageProvider(provider)),
            ),
          ),
        );
        if (devices.length > 1) {
          for (
            var i = 0;
            i < 100 && find.text(device.name).evaluate().isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await tester.pump();
          }
          expect(find.text(device.name), findsOneWidget);
          await tester.tap(find.text(device.name));
          await tester.pump();
        }
        for (
          var i = 0;
          i < 300 && find.text(item.name).evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pump();
          if (i > 20 &&
              i % 10 == 0 &&
              find
                  .byKey(const ValueKey('media-gallery'))
                  .evaluate()
                  .isNotEmpty) {
            await tester.drag(
              find.byKey(const ValueKey('media-gallery')),
              const Offset(0, -300),
            );
            await tester.pump();
          }
        }
        expect(
          find.text(item.name),
          findsOneWidget,
          reason: 'The real phone media was not shown in the grid',
        );
        final thumbnails = find.byWidgetPredicate(
          (widget) =>
              widget is Ink &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).image != null,
        );
        for (var i = 0; i < 100 && thumbnails.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pump();
        }
        expect(
          thumbnails,
          findsWidgets,
          reason: 'No real phone thumbnail was displayed',
        );
        await tester.ensureVisible(find.text(item.name));
        await tester.pumpAndSettle();
        await tester.tap(find.text(item.name));
        await tester.pump();
        final photosTab = find.text(
          'Photos (${catalog.count(MediaCategory.photos)})',
        );
        await tester.ensureVisible(photosTab);
        await tester.tap(photosTab);
        await tester.pumpAndSettle();
        expect(find.textContaining('1 selected ·'), findsOneWidget);
        await tester.tap(find.text('Choose folder'));
        await tester.pump();
        await tester.tap(find.text('Copy'));
        for (
          var i = 0;
          i < 300 &&
              find
                  .textContaining('Copy finished. See results below.')
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pump();
        }
        expect(
          find.textContaining('Copy finished. See results below.'),
          findsOneWidget,
        );
        final files = await folder
            .list()
            .where((entry) => entry is File)
            .cast<File>()
            .toList();
        expect(files, hasLength(1));
        expect(await files.single.length(), item.size);
        expect(await sha256.bind(files.single.openRead()).first, sourceHash);
        await tester.pumpWidget(const SizedBox());
      } finally {
        picker.FilePickerPlatform.instance = previous;
      }
    });
  });
}
