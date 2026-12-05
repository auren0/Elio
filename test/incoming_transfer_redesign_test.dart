import 'dart:io';

import 'package:elio/core/security/device_identity.dart';
import 'package:elio/core/transfers/companion_transfer_log.dart';
import 'package:elio/core/transfers/network_addresses.dart';
import 'package:elio/features/transfers/android_companion_screen.dart';
import 'package:elio/features/transfers/companion_transfer_history_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity own;
  late Directory destination;

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    own = await DeviceIdentityStore().loadOrCreate();
  });

  setUp(() async {
    destination = await Directory.systemTemp.createTemp('elio_incoming_redesign_');
    CompanionTransferLogStore.instance.clear();
  });

  tearDown(() async {
    if (await destination.exists()) await destination.delete(recursive: true);
    CompanionTransferLogStore.instance.clear();
  });

  group('Windows Incoming Transfers Redesign', () {
    testWidgets('shows compact state initially without endless log rows', (tester) async {
      await tester.pumpWidget(
        _app(
          AndroidCompanionScreen(
            initialAddresses: const [
              NetworkAddressOption(
                interfaceName: 'Loopback',
                address: '127.0.0.1',
                isPrivate: false,
                isVirtual: false,
              ),
            ],
            debugIdentity: own,
            initialDestination: destination,
            initialPeers: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Incoming transfers'), findsOneWidget);
      expect(
        find.text('No incoming transfers yet. Approved files appear here.'),
        findsOneWidget,
      );
      final historyBtn = find.byKey(
        const ValueKey('incoming-transfer-history-button'),
      );
      expect(historyBtn, findsOneWidget);
      expect(find.text('Transfer history'), findsWidgets);

      // Verify clicking Transfer history opens the history screen
      await tester.ensureVisible(historyBtn);
      await tester.pumpAndSettle();
      await tester.tap(historyBtn);
      await tester.pumpAndSettle();

      expect(find.byType(CompanionTransferHistoryScreen), findsOneWidget);
    });

    testWidgets('shows short batch summary and does not render 50 individual file rows on main screen', (tester) async {
      final session = CompanionTransferLogStore.instance.startSession(
        sessionId: 'batch-test-50',
        peerDeviceName: 'Pixel 8',
        isReceiver: true,
        totalPlannedFiles: 50,
        totalPlannedBytes: 50000,
      );

      for (var i = 0; i < 50; i++) {
        session.add(CompanionLogEntry(
          name: 'photo_test_$i.jpg',
          size: 1000,
          status: CompanionLogStatus.success,
          timestamp: DateTime.now(),
          sha256: 'a' * 64,
          savedPath: '${destination.path}/photo_test_$i.jpg',
        ));
      }
      session.markCompleted();

      await tester.pumpWidget(
        _app(
          AndroidCompanionScreen(
            initialAddresses: const [
              NetworkAddressOption(
                interfaceName: 'Loopback',
                address: '127.0.0.1',
                isPrivate: false,
                isVirtual: false,
              ),
            ],
            debugIdentity: own,
            initialDestination: destination,
            initialPeers: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Main screen shows the short summary
      expect(find.text('Latest transfer'), findsOneWidget);
      expect(find.text('Device: Pixel 8'), findsOneWidget);
      expect(find.textContaining('50 of 50 files verified'), findsOneWidget);

      // Main screen DOES NOT render 50 individual file rows!
      expect(find.text('photo_test_0.jpg'), findsNothing);
      expect(find.text('photo_test_49.jpg'), findsNothing);

      // But opening Transfer History shows them
      final historyBtn = find.byKey(
        const ValueKey('incoming-transfer-history-button'),
      );
      await tester.ensureVisible(historyBtn);
      await tester.pumpAndSettle();
      await tester.tap(historyBtn);
      await tester.pumpAndSettle();

      expect(find.byType(CompanionTransferHistoryScreen), findsOneWidget);
      expect(find.text('Pixel 8'), findsOneWidget);

      // Expand to view file items
      await tester.tap(find.text('Pixel 8'));
      await tester.pumpAndSettle();
      expect(find.text('photo_test_0.jpg'), findsOneWidget);
    });
  });
}
