import 'dart:io';

import 'package:elio/core/transfers/file_integrity.dart';
import 'package:elio/core/security/device_identity.dart';
import 'package:elio/core/transfers/transfer_file.dart';
import 'package:elio/main.dart';
import 'package:elio/features/gallery/gallery_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

void main() {
  test('capture dates require a valid EXIF calendar date', () {
    expect(parseCaptureDate('2024:02:29 12:30:00'), DateTime(2024, 2, 29));
    expect(parseCaptureDate('2023:02:29 12:30:00'), isNull);
    expect(parseCaptureDate('unknown'), isNull);
  });
  const digest =
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
  test('rejects unsafe names, sizes and digests', () {
    for (final name in ['', '..', '../a', r'a\b', 'CON.txt', 'a:', 'a.']) {
      expect(
        () => TransferFile(name: name, size: 0, sha256: digest),
        throwsFormatException,
      );
    }
    expect(
      () => TransferFile(name: 'photo.jpg', size: -1, sha256: digest),
      throwsFormatException,
    );
    expect(
      () => TransferFile(name: 'photo.jpg', size: 0, sha256: 'bad'),
      throwsFormatException,
    );
    expect(TransferFile(name: 'photo.jpg', size: 0, sha256: digest).size, 0);
  });
  test('hashes an empty file and detects changes', () async {
    final dir = await Directory.systemTemp.createTemp('elio_test_');
    try {
      final file = File('${dir.path}/file');
      await file.writeAsBytes([]);
      expect(await sha256File(file), digest);
      await file.writeAsString('abc');
      expect(
        await sha256File(file),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    } finally {
      await dir.delete(recursive: true);
    }
  });
  testWidgets('shows honest availability and changes theme', (tester) async {
    SharedPreferences.setMockInitialValues({'appearance.language': 'en'});
    FlutterSecureStorage.setMockInitialValues({});
    await tester.runAsync(() async => DeviceIdentityStore().loadOrCreate());
    await tester.pumpWidget(const ElioApp());
    await tester.pumpAndSettle();
    if (Platform.isWindows || Platform.isLinux) {
      expect(find.text('Import from phone'), findsOneWidget);
      await tester.tap(find.text('Nearby'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Discovery is not available yet'), findsOneWidget);
    await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Appearance'))).brightness,
      Brightness.dark,
    );
  });
}
