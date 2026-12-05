import 'dart:typed_data';

import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const phone = UsbDevice(
  id: 'phone',
  name: 'Test phone',
  manufacturer: 'Android',
);
const tablet = UsbDevice(
  id: 'tablet',
  name: 'Test tablet',
  manufacturer: 'Android',
);
const photo = UsbMedia(id: 'photo', name: 'photo.jpg', size: 4, video: false);
const video = UsbMedia(id: 'video', name: 'clip.mp4', size: 3, video: true);

class ConnectionProvider implements UsbMediaProvider {
  ConnectionProvider({this.available = const [], this.items = const []});
  List<UsbDevice> available;
  List<UsbMedia> items;
  int devicesCalls = 0;

  @override
  Future<List<UsbDevice>> devices() async {
    devicesCalls++;
    return available;
  }

  @override
  Stream<UsbMedia> media(UsbDevice device) => Stream.fromIterable(items);

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      Stream.value(const [1, 2, 3, 4]);
}

Future<void> pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int attempts = 200,
}) async {
  for (var i = 0; i < attempts && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(finder, findsOneWidget);
}

Future<void> waitForReal(
  WidgetTester tester,
  Finder finder, {
  int attempts = 200,
}) async {
  for (var i = 0; i < attempts && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

Widget app(ConnectionProvider provider) => MaterialApp(
  home: Scaffold(
    body: UsbImportScreen(
      provider: provider,
      pollInterval: const Duration(milliseconds: 50),
    ),
  ),
);

void main() {
  test('connection assistant instructions are localized', () {
    const ru = AppLocalizations(Locale('ru'));
    const en = AppLocalizations(Locale('en'));
    expect(
      ru.text('Connect your phone to the computer using USB.'),
      'Подключите телефон к компьютеру через USB.',
    );
    expect(ru.text('Unlock your phone.'), 'Разблокируйте телефон.');
    expect(
      ru.text('Open the USB settings on your phone.'),
      'Откройте настройки USB на телефоне.',
    );
    expect(ru.text('Select File transfer.'), 'Выберите «Передача файлов».');
    expect(
      en.text('Connect your iPhone to the computer using USB.'),
      'Connect your iPhone to the computer using USB.',
    );
    expect(
      ru.text('If prompted, tap Trust or allow photo access.'),
      'Если появится запрос, нажмите «Доверять» или разрешите доступ к фотографиям.',
    );
    expect(ru.text('Looking for devices'), 'Поиск устройств');
    expect(
      ru.text('No accessible device found'),
      'Доступные устройства не найдены',
    );
  });

  testWidgets('shows Android instructions when no phone is connected', (
    tester,
  ) async {
    final provider = ConnectionProvider();
    await tester.pumpWidget(app(provider));
    await pumpUntil(tester, find.text('No accessible device found'));
    expect(find.byKey(const ValueKey('connection-assistant')), findsOneWidget);
    expect(find.text('Connect your phone with a USB cable'), findsOneWidget);
    expect(
      find.text('Connect your phone to the computer using USB.'),
      findsOneWidget,
    );
    expect(find.text('Unlock your phone.'), findsOneWidget);
    expect(find.text('Open the USB settings on your phone.'), findsOneWidget);
    expect(find.text('Select File transfer.'), findsOneWidget);
    expect(
      find.textContaining('Elio cannot switch Android to file transfer'),
      findsOneWidget,
    );
    expect(find.text('Refresh devices'), findsOneWidget);

    final before = provider.devicesCalls;
    await tester.tap(find.text('Refresh devices'));
    await tester.pump();
    await tester.pump();
    expect(provider.devicesCalls, greaterThan(before));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('switches between Android and iPhone instructions', (
    tester,
  ) async {
    final provider = ConnectionProvider();
    await tester.pumpWidget(app(provider));
    await pumpUntil(tester, find.text('No accessible device found'));
    expect(find.text('Select File transfer.'), findsOneWidget);

    await tester.tap(find.text('iPhone'));
    await tester.pump();
    expect(
      find.text('Connect your iPhone to the computer using USB.'),
      findsOneWidget,
    );
    expect(find.text('Unlock your iPhone.'), findsOneWidget);
    expect(
      find.text('If prompted, tap Trust or allow photo access.'),
      findsOneWidget,
    );
    expect(
      find.text('Wait for your iPhone to appear in Elio.'),
      findsOneWidget,
    );
    expect(find.text('Select File transfer.'), findsNothing);
    expect(
      find.textContaining('install the Apple Devices app'),
      findsOneWidget,
    );

    await tester.tap(find.text('Android'));
    await tester.pump();
    expect(find.text('Select File transfer.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('detects a phone that becomes accessible after a failed scan', (
    tester,
  ) async {
    final provider = ConnectionProvider(items: [photo]);
    await tester.pumpWidget(app(provider));
    await pumpUntil(tester, find.text('No accessible device found'));

    provider.available = [phone];
    await pumpUntil(tester, find.text(photo.name));
    expect(find.text(phone.name), findsOneWidget);
    expect(find.textContaining('Connected and ready'), findsOneWidget);
    expect(find.byKey(const ValueKey('connection-assistant')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('handles disconnect and reconnect automatically', (tester) async {
    await tester.runAsync(() async {
      final provider = ConnectionProvider(available: [phone], items: [photo]);
      await tester.pumpWidget(app(provider));
      await waitForReal(tester, find.text(photo.name));

      provider.available = [];
      await waitForReal(
        tester,
        find.text('Connect your phone with a USB cable'),
      );
      expect(find.text('Device disconnected'), findsOneWidget);

      provider.available = [phone];
      await waitForReal(tester, find.text(photo.name));
      expect(find.text(phone.name), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('deduplicates repeated discovery results', (tester) async {
    final provider = ConnectionProvider(
      available: [phone, phone],
      items: [photo],
    );
    await tester.pumpWidget(app(provider));
    await pumpUntil(tester, find.text(photo.name));
    expect(find.text(phone.name), findsOneWidget);
    expect(find.text('Choose a connected device'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('keeps device selection when multiple phones are connected', (
    tester,
  ) async {
    final provider = ConnectionProvider(
      available: [phone, tablet],
      items: [photo, video],
    );
    await tester.pumpWidget(app(provider));
    await pumpUntil(tester, find.text('Choose a connected device'));
    expect(find.text('Device detected'), findsOneWidget);
    await tester.tap(find.text(tablet.name));
    await pumpUntil(tester, find.text(photo.name));
    expect(find.text(tablet.name), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('stops polling after disposal', (tester) async {
    final provider = ConnectionProvider();
    await tester.pumpWidget(app(provider));
    await pumpUntil(tester, find.text('No accessible device found'));
    final calls = provider.devicesCalls;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(provider.devicesCalls, calls);
  });

  testWidgets('assistant adapts to a narrow window without overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(380, 700));
    try {
      final provider = ConnectionProvider();
      await tester.pumpWidget(app(provider));
      await pumpUntil(tester, find.text('No accessible device found'));
      await tester.tap(find.text('iPhone'));
      await tester.pump();
      expect(find.text('Refresh devices'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    } finally {
      await tester.binding.setSurfaceSize(null);
    }
  });
}
