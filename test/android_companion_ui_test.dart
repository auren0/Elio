import 'dart:io';

import 'package:elio/core/move/android_move_foundation.dart';
import 'package:elio/core/move/android_move_gate.dart';
import 'package:elio/core/security/device_identity.dart';
import 'package:elio/core/security/trusted_devices.dart';
import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_receiver.dart';
import 'package:elio/core/transfers/network_addresses.dart';
import 'package:elio/core/transfers/network_transfer.dart';
import 'package:elio/features/transfers/android_companion_screen.dart';
import 'package:elio/features/transfers/companion_widgets.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _loopback = NetworkAddressOption(
  interfaceName: 'Loopback test',
  address: '127.0.0.1',
  isPrivate: false,
  isVirtual: false,
);

Widget _app(Widget home, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  supportedLocales: const [Locale('ru'), Locale('en')],
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 250 && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(finder, findsOneWidget);
}

Future<void> _waitForEnabled(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 250; i++) {
    final button = tester.widget<ButtonStyleButton>(finder);
    if (button.onPressed != null) return;
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(tester.widget<ButtonStyleButton>(finder).onPressed, isNotNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity own;
  late DeviceIdentity phone;
  late DeviceIdentity phone2;
  late Directory destination;

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    own = await DeviceIdentityStore().loadOrCreate();
    FlutterSecureStorage.setMockInitialValues({});
    phone = await DeviceIdentityStore().loadOrCreate();
    FlutterSecureStorage.setMockInitialValues({});
    phone2 = await DeviceIdentityStore().loadOrCreate();
  });

  setUp(() async {
    destination = await Directory.systemTemp.createTemp('elio_ui_receiver_');
  });
  tearDown(() async {
    if (await destination.exists()) await destination.delete(recursive: true);
  });

  testWidgets('receiver form does not overlap at 380x700', (tester) async {
    tester.view.physicalSize = const Size(380, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        AndroidCompanionScreen(
          initialAddresses: const [_loopback],
          debugIdentity: own,
          initialPeers: const [],
        ),
        locale: const Locale('ru'),
      ),
    );
    await tester.pumpAndSettle();

    final portField = find.byKey(const ValueKey('receiver-port'));
    final destinationButton = find.byKey(
      const ValueKey('receiver-destination-button'),
    );
    final startButton = find.byKey(const ValueKey('receiver-start'));
    expect(portField, findsOneWidget);
    expect(destinationButton, findsOneWidget);
    expect(startButton, findsOneWidget);

    final portRect = tester.getRect(portField);
    final destinationRect = tester.getRect(destinationButton);
    final startRect = tester.getRect(startButton);
    expect(destinationRect.top, greaterThanOrEqualTo(portRect.bottom + 8));
    expect(startRect.top, greaterThanOrEqualTo(destinationRect.bottom + 8));
    expect(startRect.height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('receiver form stays separated at 1200x800', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        AndroidCompanionScreen(
          initialAddresses: const [_loopback],
          debugIdentity: own,
          initialPeers: const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final portRect = tester.getRect(
      find.byKey(const ValueKey('receiver-port')),
    );
    final startRect = tester.getRect(
      find.byKey(const ValueKey('receiver-start')),
    );
    expect(startRect.top, greaterThan(portRect.bottom));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Russian and English labels update without losing state', (
    tester,
  ) async {
    final locale = ValueNotifier(const Locale('ru'));
    addTearDown(locale.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<Locale>(
        valueListenable: locale,
        builder: (_, value, _) => _app(
          AndroidCompanionScreen(
            initialAddresses: const [_loopback],
            debugIdentity: own,
            initialPeers: const [],
          ),
          locale: value,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Копирование с Android'), findsOneWidget);
    expect(find.text('1. Сетевой адрес компьютера'), findsOneWidget);
    expect(find.text('Приёмник остановлен.'), findsOneWidget);
    expect(
      find.text('Отпечаток сертификата компьютера SHA-256'),
      findsOneWidget,
    );
    expect(find.byTooltip('Копировать адрес'), findsOneWidget);
    expect(find.text('Start read-only receiver'), findsNothing);
    expect(find.text('Receiver port'), findsNothing);

    locale.value = const Locale('en');
    await tester.pumpAndSettle();
    expect(find.text('Android companion copy'), findsOneWidget);
    expect(find.text('1. Desktop network address'), findsOneWidget);
    expect(find.text('Receiver is stopped.'), findsOneWidget);
    expect(
      find.text('Desktop certificate SHA-256 fingerprint'),
      findsOneWidget,
    );
    expect(find.byTooltip('Copy address'), findsOneWidget);
    expect(find.text('Start read-only receiver'), findsOneWidget);
    expect(find.text('Копирование с Android'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('startup failure is shown with the attempted endpoint', (
    tester,
  ) async {
    final trustedPhone = TrustedDevice(
      dnsName: phone.dnsName,
      certificate: phone.certificate,
      deviceName: 'Pixel 8',
    );
    await tester.pumpWidget(
      _app(
        AndroidCompanionScreen(
          initialAddresses: const [_loopback],
          initialDestination: destination,
          debugIdentity: own,
          initialPeers: [trustedPhone],
          debugBinder:
              ({
                required InternetAddress address,
                required int port,
                required TransferIdentity identity,
              }) async => throw const SocketException(
                'Failed to create server socket (bind)',
              ),
        ),
      ),
    );
    await _waitFor(tester, find.text('Pixel 8'));
    final startButton = find.byKey(const ValueKey('receiver-start'));
    await _waitForEnabled(tester, startButton);
    await tester.ensureVisible(startButton);
    await tester.pump();
    await tester.tap(startButton);
    await _waitFor(tester, find.textContaining('Port 49329 is already in use'));
    expect(find.textContaining('Receiver: Failed'), findsOneWidget);
    expect(find.text('127.0.0.1:49329'), findsOneWidget);
    expect(find.textContaining('Receiver: Listening'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('receiver UI binds the selected address and reports listening', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      final trustedPhone = TrustedDevice(
        dnsName: phone.dnsName,
        certificate: phone.certificate,
        deviceName: 'Pixel 8',
      );
      await tester.pumpWidget(
        _app(
          AndroidCompanionScreen(
            initialAddresses: const [_loopback],
            initialDestination: destination,
            debugIdentity: own,
            initialPeers: [trustedPhone],
            debugBinder:
                ({
                  required InternetAddress address,
                  required int port,
                  required TransferIdentity identity,
                }) => AndroidCompanionTransfer.bind(
                  address: address,
                  port: port,
                  identity: identity,
                ),
          ),
        ),
      );
      try {
        await _waitFor(tester, find.text('Pixel 8'));
        await tester.enterText(
          find.byKey(const ValueKey('receiver-port')),
          '$port',
        );
        await tester.pump();
        final startButton = find.byKey(const ValueKey('receiver-start'));
        await _waitForEnabled(tester, startButton);
        await tester.ensureVisible(startButton);
        await tester.pump();
        await tester.tap(startButton);
        await _waitFor(tester, find.textContaining('Receiver: Listening'));
        expect(find.text('127.0.0.1:$port'), findsOneWidget);
        await expectLater(
          ServerSocket.bind(InternetAddress.loopbackIPv4, port),
          throwsA(isA<SocketException>()),
        );
        final stopButton = find.byKey(const ValueKey('receiver-stop'));
        await tester.ensureVisible(stopButton);
        await tester.pump();
        await tester.tap(stopButton);
        for (
          var i = 0;
          i < 150 &&
              find.textContaining('Receiver: Stopped').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
        }
        expect(find.textContaining('Receiver: Stopped'), findsOneWidget);
        final released = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        await released.close();
      } finally {
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('failed status card is localized', (tester) async {
    await tester.pumpWidget(
      _app(
        const Scaffold(
          body: ListenerStatusCard(
            phase: ListenerPhase.failed,
            title: 'Приёмник',
            address: '192.168.0.131',
            port: 49329,
            message: 'Port 49329 is already in use.',
          ),
        ),
        locale: const Locale('ru'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Приёмник: Ошибка'), findsOneWidget);
    expect(find.text('192.168.0.131:49329'), findsOneWidget);
    expect(find.text('Port 49329 is already in use.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('precise diagnostics for media read failure are localized in RU and EN', (tester) async {
    const errorCases = [
      (
        'PERMISSION_DENIED',
        'Permission denied for media URI',
        'Media permission denied on phone: Permission denied for media URI. No media was changed.',
        'Доступ к медиафайлам на телефоне запрещён: Permission denied for media URI. Медиафайлы не изменялись.',
      ),
      (
        'MEDIA_NOT_FOUND',
        'Original media file not found on disk',
        'Original media not found on phone: Original media file not found on disk. No media was changed.',
        'Оригинал медиафайла не найден на телефоне: Original media file not found on disk. Медиафайлы не изменялись.',
      ),
      (
        'PROVIDER_ERROR',
        'Content provider returned null stream',
        'Android media provider error: Content provider returned null stream. No media was changed.',
        'Ошибка поставщика медиа Android: Content provider returned null stream. Медиафайлы не изменялись.',
      ),
      (
        'INVALID_URI',
        'Unsupported media URI: file:///foo.jpg',
        'Invalid media URI on phone: Unsupported media URI: file:///foo.jpg. No media was changed.',
        'Недопустимый URI медиафайла на телефоне: Unsupported media URI: file:///foo.jpg. Медиафайлы не изменялись.',
      ),
      (
        'SESSION_EXPIRED',
        'Selection expired',
        'Session expired. Select the items again and retry; the original is retained.',
        'Сеанс истёк. Выберите элементы снова и повторите; оригинал сохранён.',
      ),
      (
        'SESSION_INVALID',
        'MediaStore version changed',
        'Selected item changed or is invalid: MediaStore version changed. Select it again; original retained.',
        'Выбранный элемент изменился или недопустим: MediaStore version changed. Выберите его снова; оригинал сохранён.',
      ),
    ];

    for (final (code, message, expectedEn, expectedRu) in errorCases) {
      // Test EN localization
      late BuildContext enContext;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) {
              enContext = context;
              return const SizedBox();
            },
          ),
          locale: const Locale('en'),
        ),
      );
      if (code == 'SESSION_EXPIRED') {
        expect(enContext.tr('Session expired. Select the items again and retry; the original is retained.'), expectedEn);
      } else if (code == 'PERMISSION_DENIED') {
        expect(
          enContext.trf('Media permission denied on phone: {error}. No media was changed.', {'error': message}),
          expectedEn,
        );
      } else if (code == 'MEDIA_NOT_FOUND') {
        expect(
          enContext.trf('Original media not found on phone: {error}. No media was changed.', {'error': message}),
          expectedEn,
        );
      } else if (code == 'PROVIDER_ERROR') {
        expect(
          enContext.trf('Android media provider error: {error}. No media was changed.', {'error': message}),
          expectedEn,
        );
      } else if (code == 'INVALID_URI') {
        expect(
          enContext.trf('Invalid media URI on phone: {error}. No media was changed.', {'error': message}),
          expectedEn,
        );
      } else if (code == 'SESSION_INVALID') {
        expect(
          enContext.trf('Selected item changed or is invalid: {error}. Select it again; original retained.', {'error': message}),
          expectedEn,
        );
      }

      // Test RU localization
      late BuildContext ruContext;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) {
              ruContext = context;
              return const SizedBox();
            },
          ),
          locale: const Locale('ru'),
        ),
      );
      if (code == 'SESSION_EXPIRED') {
        expect(ruContext.tr('Session expired. Select the items again and retry; the original is retained.'), expectedRu);
      } else if (code == 'PERMISSION_DENIED') {
        expect(
          ruContext.trf('Media permission denied on phone: {error}. No media was changed.', {'error': message}),
          expectedRu,
        );
      } else if (code == 'MEDIA_NOT_FOUND') {
        expect(
          ruContext.trf('Original media not found on phone: {error}. No media was changed.', {'error': message}),
          expectedRu,
        );
      } else if (code == 'PROVIDER_ERROR') {
        expect(
          ruContext.trf('Android media provider error: {error}. No media was changed.', {'error': message}),
          expectedRu,
        );
      } else if (code == 'INVALID_URI') {
        expect(
          ruContext.trf('Invalid media URI on phone: {error}. No media was changed.', {'error': message}),
          expectedRu,
        );
      } else if (code == 'SESSION_INVALID') {
        expect(
          ruContext.trf('Selected item changed or is invalid: {error}. Select it again; original retained.', {'error': message}),
          expectedRu,
        );
      }
    }
  });

  testWidgets('destination disk space error is localized in RU and EN', (tester) async {
    late BuildContext enContext;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            enContext = context;
            return const SizedBox();
          },
        ),
        locale: const Locale('en'),
      ),
    );
    expect(
      enContext.tr('Insufficient disk space on destination. Free up disk space and try again.'),
      'Insufficient disk space on destination. Free up disk space and try again.',
    );

    late BuildContext ruContext;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            ruContext = context;
            return const SizedBox();
          },
        ),
        locale: const Locale('ru'),
      ),
    );
    expect(
      ruContext.tr('Insufficient disk space on destination. Free up disk space and try again.'),
      'Недостаточно свободного места на диске назначения. Освободите место и повторите попытку.',
    );
  });

  testWidgets('dropdown displays real device names and handles duplicates', (tester) async {
    final device1 = TrustedDevice(
      dnsName: phone.dnsName,
      certificate: phone.certificate,
      deviceName: 'Pixel 8',
    );
    final device2 = TrustedDevice(
      dnsName: phone2.dnsName,
      certificate: phone2.certificate,
      deviceName: 'Pixel 8', // duplicate name
    );

    await tester.pumpWidget(
      _app(
        AndroidCompanionScreen(
          initialAddresses: const [_loopback],
          initialDestination: destination,
          debugIdentity: own,
          initialPeers: [device1, device2],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Since both have the same deviceName 'Pixel 8', they are disambiguated by short ID
    final id1 = phone.dnsName.substring(5, 13);
    final id2 = phone2.dnsName.substring(5, 13);
    expect(find.text('Pixel 8 ($id1)'), findsOneWidget);
    expect(find.text('Pixel 8 ($id2)'), findsNothing); // Dropdown only displays selected item until opened

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dropdown displays custom nickname over device name', (tester) async {
    final device = TrustedDevice(
      dnsName: phone.dnsName,
      certificate: phone.certificate,
      deviceName: 'Pixel 8',
      customName: 'My Favorite Phone',
    );

    await tester.pumpWidget(
      _app(
        AndroidCompanionScreen(
          initialAddresses: const [_loopback],
          initialDestination: destination,
          debugIdentity: own,
          initialPeers: [device],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('My Favorite Phone'), findsOneWidget);
    expect(find.text('Pixel 8'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  group('Move batch limit', () {
    Future<List<String>> pressMove(WidgetTester tester, int count) async {
      const channel = MethodChannel('elio/android_companion');
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        return null;
      });
      AndroidMoveTestGate.setTestMode(true);
      addTearDown(() => AndroidMoveTestGate.setTestMode(false));
      tester.view.physicalSize = const Size(800, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: AndroidCompanionScreen(
            initialAddresses: const [_loopback],
            debugIdentity: own,
            initialPeers: const [],
            debugPhoneSelection: [
              for (var i = 0; i < count; i++)
                {'token': 't$i', 'name': 'p$i.jpg', 'uri': 'u$i', 'size': 1},
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('phone-test-move'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      return calls;
    }

    testWidgets('51 files are refused before anything is copied', (
      tester,
    ) async {
      final calls = await pressMove(tester, androidMoveMaxItems + 1);
      expect(
        find.text(
          'Move is limited to 50 files; 51 are selected. Nothing was copied or removed.',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('confirm-dev-move-test-btn')),
        findsNothing,
      );
      expect(calls, isNot(contains('stage')));
    });

    testWidgets('50 files reach the confirmation dialog', (tester) async {
      await pressMove(tester, androidMoveMaxItems);
      expect(
        find.byKey(const ValueKey('confirm-dev-move-test-btn')),
        findsOneWidget,
      );
    });
  });

  group('Move test mode through the Developer Options menu', () {
    Future<void> open(WidgetTester tester, {required int picked}) async {
      tester.view.physicalSize = const Size(800, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() => AndroidMoveTestGate.setTestMode(false));
      AndroidMoveTestGate.setTestMode(false);
      await tester.pumpWidget(
        MaterialApp(
          home: AndroidCompanionScreen(
            initialAddresses: const [_loopback],
            debugIdentity: own,
            initialPeers: const [],
            debugPhoneSelection: [
              for (var i = 0; i < picked; i++)
                {'token': 't$i', 'name': 'p$i.jpg', 'uri': 'u$i', 'size': 1},
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> toggle(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('companion-dev-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enable Move Test Mode'));
      await tester.pumpAndSettle();
    }

    testWidgets('menu item enables it and the Move panel appears', (
      tester,
    ) async {
      await open(tester, picked: 2);
      expect(find.byKey(const ValueKey('phone-test-move')), findsNothing);
      await toggle(tester);
      expect(AndroidMoveTestGate.isTestModeEnabled, isTrue);
      expect(find.byKey(const ValueKey('phone-test-move')), findsOneWidget);
      await toggle(tester);
      expect(AndroidMoveTestGate.isTestModeEnabled, isFalse);
      expect(find.byKey(const ValueKey('phone-test-move')), findsNothing);
    });

    testWidgets('with nothing selected the mode is on but no panel shows', (
      tester,
    ) async {
      await open(tester, picked: 0);
      await toggle(tester);
      expect(AndroidMoveTestGate.isTestModeEnabled, isTrue);
      expect(find.byKey(const ValueKey('phone-test-move')), findsNothing);
    });
  });

  testWidgets('Move confirmation dialog title fits a ~285 px wide dialog', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('elio/android_companion'),
      (call) async => null,
    );
    AndroidMoveTestGate.setTestMode(true);
    addTearDown(() => AndroidMoveTestGate.setTestMode(false));
    // 365 px minus the dialog's 2 x 40 px inset leaves a 285 px dialog.
    tester.view.physicalSize = const Size(365, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidCompanionScreen(
          initialAddresses: const [_loopback],
          debugIdentity: own,
          initialPeers: const [],
          debugPhoneSelection: const [
            {'token': 't0', 'name': 'p0.jpg', 'uri': 'u0', 'size': 1},
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('phone-test-move'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('confirm-dev-move-test-btn')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
