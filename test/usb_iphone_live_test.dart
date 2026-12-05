import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:elio/core/usb/usb_importer.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const live = bool.fromEnvironment('ELIO_IPHONE_LIVE_TEST');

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

class _PageProvider implements UsbMediaProvider {
  _PageProvider(this.delegate);
  final UsbMediaProvider delegate;
  @override
  Future<List<UsbDevice>> devices() => delegate.devices();
  @override
  Stream<UsbMedia> media(UsbDevice device) => delegate.media(device).take(80);
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      delegate.original(device, item);
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) =>
      delegate.thumbnail(device, item);
}

void main() {
  testWidgets(
    'real iPhone HEIC gallery, thumbnail, import and MOV transfer',
    skip: !live,
    (tester) async {
      await tester.runAsync(() async {
        final provider = WindowsUsbMediaProvider(
          executable: File('build/windows/x64/runner/Debug/elio_wpd.exe')
              .absolute
              .path,
        );
        final devices = await provider.devices();
        final phones = devices.where((device) => device.isAppleMobile).toList();
        expect(
          phones,
          hasLength(1),
          reason: 'Connect one unlocked and trusted iPhone',
        );
        final phone = phones.single;
        final media = await provider.media(phone).take(80).toList();
        expect(media, isNotEmpty);
        final pictures = media
            .where(
              (item) =>
                  !item.video &&
                  RegExp(
                    r'\.hei[cf]$',
                    caseSensitive: false,
                  ).hasMatch(item.name) &&
                  item.size != null &&
                  item.size! > 0 &&
                  item.size! < 20000000,
            )
            .toList();
        final movies =
            media
                .where(
                  (item) =>
                      item.video &&
                      item.name.toLowerCase().endsWith('.mov') &&
                      item.size != null &&
                      item.size! > 0 &&
                      item.size! < 50000000,
                )
                .toList()
              ..sort((a, b) => a.size!.compareTo(b.size!));
        expect(
          pictures,
          isNotEmpty,
          reason: 'No small HEIC photo exposed by this iPhone',
        );
        expect(
          movies,
          isNotEmpty,
          reason: 'No small MOV video exposed by this iPhone',
        );
        UsbMedia? selected;
        for (final item in pictures.take(8)) {
          final thumbnail = await provider.thumbnail(phone, item);
          if (thumbnail == null) continue;
          try {
            final codec = await ui.instantiateImageCodec(thumbnail);
            final frame = await codec.getNextFrame();
            expect(frame.image.width, greaterThan(0));
            expect(frame.image.height, greaterThan(0));
            frame.image.dispose();
            codec.dispose();
            selected = item;
            break;
          } catch (_) {
            continue;
          }
        }
        expect(
          selected,
          isNotNull,
          reason: 'No decodable thumbnail for sampled HEIC photos',
        );
        final picture = selected!;
        final sourceHash = await sha256
            .bind(provider.original(phone, picture))
            .first;
        final parent = await Directory('build/iphone-real-device-check')
            .create(recursive: true);
        final folder = await parent.createTemp('import_');
        final oldPicker = picker.FilePickerPlatform.instance;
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
              i < 100 && find.text(phone.name).evaluate().isEmpty;
              i++
            ) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
              await tester.pump();
            }
            expect(find.text(phone.name), findsOneWidget);
            await tester.tap(find.text(phone.name));
            await tester.pump();
          }
          for (
            var i = 0;
            i < 300 && find.text(picture.name).evaluate().isEmpty;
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
            find.text(picture.name),
            findsOneWidget,
            reason: 'Real iPhone photo not shown',
          );
          expect(
            find.textContaining('The iPhone may convert files'),
            findsOneWidget,
          );
          final previews = find.byWidgetPredicate(
            (widget) =>
                widget is Ink &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).image != null,
          );
          for (var i = 0; i < 100 && previews.evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await tester.pump();
          }
          expect(previews, findsWidgets);
          await tester.ensureVisible(find.text(picture.name));
          await tester.pumpAndSettle();
          await tester.tap(find.text(picture.name));
          await tester.pump();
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
          final output = File(
            '${folder.path}${Platform.pathSeparator}${picture.name}',
          );
          expect(await output.length(), picture.size);
          expect(await sha256.bind(output.openRead()).first, sourceHash);
          final header = await output.openRead(0, 12).first;
          expect(String.fromCharCodes(header.sublist(4, 8)), 'ftyp');
          await tester.pumpWidget(const SizedBox());
          final video = movies.first;
          final videoThumbnail = await provider.thumbnail(phone, video);
          expect(
            videoThumbnail,
            isNotNull,
            reason: 'The iPhone did not expose a MOV thumbnail',
          );
          final videoCodec = await ui.instantiateImageCodec(videoThumbnail!);
          final videoFrame = await videoCodec.getNextFrame();
          expect(videoFrame.image.width, greaterThan(0));
          expect(videoFrame.image.height, greaterThan(0));
          videoFrame.image.dispose();
          videoCodec.dispose();
          final videoHash = await sha256
              .bind(provider.original(phone, video))
              .first;
          final files = await UsbImporter(provider).import(
            device: phone,
            items: [video],
            destination: folder,
            cancellation: UsbImportCancellation(),
          );
          expect(await files.single.length(), video.size);
          expect(await sha256.bind(files.single.openRead()).first, videoHash);
        } finally {
          picker.FilePickerPlatform.instance = oldPicker;
        }
      });
    },
  );
}
