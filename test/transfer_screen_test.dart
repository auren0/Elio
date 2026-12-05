import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:elio/core/security/device_identity.dart';
import 'package:elio/core/security/trusted_devices.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:elio/core/transfers/receiving_service.dart';
import 'package:elio/features/transfers/transfer_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart'
    show FlutterSecureStorage;
import 'package:flutter_test/flutter_test.dart';

final class _LocalFile extends PlatformFile {
  _LocalFile(this.file);
  final File file;
  @override
  String get name => file.uri.pathSegments.last;
  @override
  Uri get uri => file.uri;
  @override
  Never get xFile => throw UnimplementedError();
  @override
  int? lengthSync() => file.lengthSync();
  @override
  Future<int?> length() async => file.length();
  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();
  @override
  Stream<Uint8List> readAsByteStream() =>
      file.openRead().map(Uint8List.fromList);
}

class _Picker extends FilePickerPlatform {
  _Picker(this.files, this.directory);
  final List<File> files;
  final String directory;
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _LocalFile(files.removeAt(0));
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => directory;
}

String _fingerprint(String pem) => sha256
    .convert(base64.decode(pem.replaceAll(RegExp(r'-----[^-]+-----|\s'), '')))
    .toString();

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

/// Windows can briefly keep transferred files locked after the sockets close.
Future<void> _deleteDirectory(Directory directory) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await directory.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt >= 20) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  setUpAll(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('sends a selected file from the UI over TLS', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('elio_ui_send_');
      final originalPicker = FilePickerPlatform.instance;
      final fixture = Directory('test/fixtures/tls');
      File file(String name) => File('${fixture.path}/$name');
      final ca = await file('ca.pem').readAsBytes();
      final serverPin = _fingerprint(await file('server.pem').readAsString());
      final clientPin = _fingerprint(await file('client.pem').readAsString());
      final server = TransferIdentity(
        certificate: await file('server.pem').readAsBytes(),
        privateKey: await file('server.key').readAsBytes(),
        trustedCa: ca,
        peerSha256: clientPin,
      );
      final source = File('${dir.path}/photo.jpg');
      await source.writeAsString('ui send data');
      final destination = await Directory('${dir.path}/received').create();
      final service = await ReceivingService.start(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        identity: server,
        destination: destination,
        maxBytes: 1024,
        onOffer: (_) async => true,
        onError: (error, stack) {},
      );
      FilePickerPlatform.instance = _Picker([
        file('client.pem'),
        file('client.key'),
        file('ca.pem'),
      ], destination.path);
      try {
        await tester.pumpWidget(
          MaterialApp(home: TransferScreen(selectedFile: _LocalFile(source))),
        );
        for (final entry in {
          'Import certificate': 'Certificate loaded',
          'Import private key': 'Private key loaded',
          'Import peer CA': 'Peer CA loaded',
        }.entries) {
          await tester.tap(find.text(entry.key));
          await _pumpUntil(tester, find.text(entry.value));
        }
        await tester.enterText(find.byType(TextField).at(0), serverPin);
        await tester.enterText(find.byType(TextField).at(1), '${service.port}');
        await tester.enterText(find.byType(TextField).at(2), '127.0.0.1');
        await tester.ensureVisible(find.text('Send file'));
        await tester.tap(find.text('Send file'));
        for (
          var i = 0;
          i < 60 && !await File('${destination.path}/photo.jpg').exists();
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await tester.pump();
        expect(
          await File('${destination.path}/photo.jpg').readAsString(),
          'ui send data',
        );
        await tester.drag(find.byType(ListView).first, const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(find.text('Transfer complete.'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await service.stop();
        FilePickerPlatform.instance = originalPicker;
        await _deleteDirectory(dir);
      }
    });
  });
  testWidgets('receives a real TLS transfer after approval in the UI', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('elio_ui_');
      final originalPicker = FilePickerPlatform.instance;
      final fixture = Directory('test/fixtures/tls');
      File file(String name) => File('${fixture.path}/$name');
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final chosenPort = reservation.port;
      await reservation.close();
      final ca = await file('ca.pem').readAsBytes();
      final clientCert = await file('client.pem').readAsBytes();
      final clientKey = await file('client.key').readAsBytes();
      final clientPin = _fingerprint(await file('client.pem').readAsString());
      final serverPin = _fingerprint(await file('server.pem').readAsString());
      final source = File('${dir.path}/source.jpg');
      await source.writeAsString('real image data');
      final target = await Directory('${dir.path}/received').create();
      FilePickerPlatform.instance = _Picker([
        file('server.pem'),
        file('server.key'),
        file('ca.pem'),
      ], target.path);
      try {
        await tester.pumpWidget(const MaterialApp(home: TransferScreen()));
        for (final entry in {
          'Import certificate': 'Certificate loaded',
          'Import private key': 'Private key loaded',
          'Import peer CA': 'Peer CA loaded',
        }.entries) {
          await tester.tap(find.text(entry.key));
          await _pumpUntil(tester, find.text(entry.value));
        }
        await tester.enterText(find.byType(TextField).at(0), clientPin);
        await tester.enterText(find.byType(TextField).at(1), '$chosenPort');
        await tester.ensureVisible(find.text('Enable receiving'));
        await tester.tap(find.text('Enable receiving'));
        await _pumpUntil(tester, find.text('Stop receiving'));
        final client = TransferIdentity(
          certificate: clientCert,
          privateKey: clientKey,
          trustedCa: ca,
          peerSha256: serverPin,
        );
        final send = NetworkTransfer.send(
          host: '127.0.0.1',
          port: chosenPort,
          identity: client,
          file: source,
          name: 'photo.jpg',
        );
        for (
          var i = 0;
          i < 50 && find.text('Accept incoming file?').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        expect(find.text('Accept incoming file?'), findsOneWidget);
        await tester.tap(find.text('Accept'));
        await tester.pump();
        await send.timeout(const Duration(seconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
        expect(
          await File('${target.path}/photo.jpg').readAsString(),
          'real image data',
        );
        await tester.drag(find.byType(ListView).first, const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(find.textContaining('Saved:'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await Future<void>.delayed(const Duration(milliseconds: 100));
      } finally {
        FilePickerPlatform.instance = originalPicker;
        await _deleteDirectory(dir);
      }
    });
  });

  testWidgets(
    'dropdown and controls in TransferScreen have adequate vertical spacing',
    (tester) async {
      await tester.runAsync(() async {
        final identity = await DeviceIdentityStore().loadOrCreate();
        final peer = TrustedDevice(
          dnsName: identity.dnsName,
          certificate: identity.certificate,
        );
        FlutterSecureStorage.setMockInitialValues({
          'elio_trusted_devices_v1': jsonEncode([peer.toJson()]),
        });
        await tester.pumpWidget(
          const MaterialApp(
            home: TransferScreen(),
          ),
        );
        for (var i = 0; i < 50 && find.byKey(const ValueKey('transfer-peer-selector')).evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        final dropdownFinder = find.byKey(const ValueKey('transfer-peer-selector'));
        expect(dropdownFinder, findsOneWidget);

        final portFinder = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Port',
        );
        expect(portFinder, findsOneWidget);

        final dropdownRect = tester.getRect(dropdownFinder);
        final portRect = tester.getRect(portFinder);

        // Verify that dropdown and port field do not touch or overlap, and have at least 12px vertical spacing
        expect(portRect.top, greaterThanOrEqualTo(dropdownRect.bottom + 12));
      });
    },
  );

  testWidgets(
    'TransferScreen remains usable and scrollable in narrow and short windows',
    (tester) async {
      await tester.runAsync(() async {
        final identity = await DeviceIdentityStore().loadOrCreate();
        final peer = TrustedDevice(
          dnsName: identity.dnsName,
          certificate: identity.certificate,
        );
        FlutterSecureStorage.setMockInitialValues({
          'elio_trusted_devices_v1': jsonEncode([peer.toJson()]),
        });

        // Test narrow window: 360 x 640
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: [Locale('ru'), Locale('en')],
            locale: Locale('ru'),
            home: TransferScreen(),
          ),
        );
        for (var i = 0; i < 50 && find.byKey(const ValueKey('transfer-peer-selector')).evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.byKey(const ValueKey('transfer-peer-selector')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Test short window: 800 x 380
        tester.view.physicalSize = const Size(800, 380);
        await tester.pumpAndSettle();
        final listFinder = find.byType(ListView);
        expect(listFinder, findsOneWidget);
        await tester.drag(listFinder, const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    },
  );
}
