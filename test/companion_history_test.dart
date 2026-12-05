import 'package:elio/core/transfers/companion_transfer_log.dart';
import 'package:elio/features/transfers/companion_transfer_history_screen.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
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

  setUp(() {
    CompanionTransferLogStore.instance.clear();
  });

  tearDown(() {
    CompanionTransferLogStore.instance.clear();
  });

  group('Transfer History Store & Batch Grouping', () {
    test('groups entries by session and calculates totals accurately', () {
      final store = CompanionTransferLogStore.instance;

      final session1 = store.startSession(
        sessionId: 'session-1',
        peerDeviceName: 'Pixel 8',
        isReceiver: true,
        totalPlannedFiles: 3,
        totalPlannedBytes: 3000,
      );

      session1.add(CompanionLogEntry(
        name: 'photo_1.jpg',
        size: 1000,
        status: CompanionLogStatus.success,
        timestamp: DateTime.now(),
        sha256: 'a' * 64,
      ));
      session1.add(CompanionLogEntry(
        name: 'photo_2.jpg',
        size: 1000,
        status: CompanionLogStatus.success,
        timestamp: DateTime.now(),
        sha256: 'b' * 64,
      ));
      session1.add(CompanionLogEntry(
        name: 'video_3.mp4',
        size: 1000,
        status: CompanionLogStatus.failed,
        timestamp: DateTime.now(),
        error: 'Network connection lost',
      ));
      session1.markCompleted();

      expect(session1.totalFiles, 3);
      expect(session1.successfulCount, 2);
      expect(session1.failedCount, 1);
      expect(session1.verifiedBytes, 2000);
      expect(session1.totalBytes, 3000);
      expect(session1.isCompleted, isTrue);

      final session2 = store.startSession(
        sessionId: 'session-2',
        peerDeviceName: 'Galaxy S24',
        isReceiver: false,
        totalPlannedFiles: 1,
        totalPlannedBytes: 500,
      );
      session2.add(CompanionLogEntry(
        name: 'doc.pdf',
        size: 500,
        status: CompanionLogStatus.success,
        timestamp: DateTime.now(),
        sha256: 'c' * 64,
      ));
      session2.markCompleted();

      expect(store.sessions.length, 2);
      expect(store.sessions[0].peerDeviceName, 'Pixel 8');
      expect(store.sessions[1].peerDeviceName, 'Galaxy S24');
    });

    test('enforces bounded in-memory retention policy of 100 sessions', () {
      final store = CompanionTransferLogStore.instance;

      for (var i = 0; i < 110; i++) {
        final s = store.startSession(
          sessionId: 'session-$i',
          peerDeviceName: 'Device-$i',
          isReceiver: true,
        );
        s.add(CompanionLogEntry(
          name: 'file_$i.jpg',
          size: 100,
          status: CompanionLogStatus.success,
          timestamp: DateTime.now(),
        ));
        s.markCompleted();
      }

      expect(store.sessions.length, 100);
      expect(store.sessions.first.sessionId, 'session-10');
      expect(store.sessions.last.sessionId, 'session-109');
    });
  });

  group('CompanionTransferHistoryScreen Widget Tests', () {
    testWidgets('displays empty state when no transfers have occurred', (tester) async {
      await tester.pumpWidget(_app(const CompanionTransferHistoryScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Transfer history'), findsOneWidget);
      expect(find.text('No transfer history yet.'), findsOneWidget);
      expect(
        find.text('History is retained for the current application session.'),
        findsOneWidget,
      );
      expect(find.byIcon(FluentIcons.history_24_regular), findsWidgets);
    });

    testWidgets('renders batch sessions, expands file list, and clears history', (tester) async {
      final store = CompanionTransferLogStore.instance;
      final session = store.startSession(
        sessionId: 'test-batch-001',
        peerDeviceName: 'Pixel 8 Pro',
        isReceiver: true,
        totalPlannedFiles: 2,
        totalPlannedBytes: 2500,
      );
      session.add(CompanionLogEntry(
        name: 'IMG_2026.jpg',
        size: 1000,
        status: CompanionLogStatus.success,
        timestamp: DateTime.now(),
        sha256: '1111222233334444555566667777888899990000aaaabbbbccccddddeeeeffff',
      ));
      session.add(CompanionLogEntry(
        name: 'VID_2026.mp4',
        size: 1500,
        status: CompanionLogStatus.failed,
        timestamp: DateTime.now(),
        error: 'Disk write error',
      ));
      session.markCompleted();

      await tester.pumpWidget(_app(const CompanionTransferHistoryScreen()));
      await tester.pumpAndSettle();

      // Verify batch session card
      expect(find.text('Pixel 8 Pro'), findsOneWidget);
      expect(find.text('Received'), findsOneWidget);
      expect(find.text('Transfer failed'), findsOneWidget);
      expect(find.textContaining('1 / 2 files'), findsOneWidget);

      // Expand the batch to see individual files
      await tester.tap(find.text('Pixel 8 Pro'));
      await tester.pumpAndSettle();

      expect(find.text('IMG_2026.jpg'), findsOneWidget);
      expect(find.text('VID_2026.mp4'), findsOneWidget);
      expect(find.textContaining('11112222333344445555666677778888'), findsOneWidget);
      expect(find.text('Disk write error'), findsOneWidget);

      // Clear history
      final clearBtn = find.byKey(const ValueKey('clear-history-button'));
      expect(clearBtn, findsOneWidget);
      await tester.tap(clearBtn);
      await tester.pumpAndSettle();

      expect(find.text('Clear transfer history?'), findsOneWidget);
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();

      expect(find.text('No transfer history yet.'), findsOneWidget);
      expect(store.sessions, isEmpty);
    });

    testWidgets('scales smoothly to hundreds of file records without freezing', (tester) async {
      final store = CompanionTransferLogStore.instance;
      final session = store.startSession(
        sessionId: 'huge-batch-500',
        peerDeviceName: 'Pixel Batch Test',
        isReceiver: true,
        totalPlannedFiles: 500,
        totalPlannedBytes: 500000,
      );

      for (var i = 0; i < 500; i++) {
        session.add(CompanionLogEntry(
          name: 'photo_$i.jpg',
          size: 1000,
          status: CompanionLogStatus.success,
          timestamp: DateTime.now(),
          sha256: 'hash_$i'.padRight(64, '0'),
        ));
      }
      session.markCompleted();

      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_app(const CompanionTransferHistoryScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Pixel Batch Test'), findsOneWidget);
      expect(find.textContaining('500 / 500 files'), findsOneWidget);

      // Expand accordion
      await tester.tap(find.text('Pixel Batch Test'));
      await tester.pumpAndSettle();

      expect(find.text('photo_0.jpg'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
