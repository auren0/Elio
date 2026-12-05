import 'package:elio/core/transfers/android_companion_transfer.dart';
import 'package:elio/core/transfers/companion_batch_manifest.dart';
import 'package:elio/core/transfers/companion_transfer_log.dart';
import 'package:elio/core/transfers/companion_transfer_tracker.dart';
import 'package:elio/features/transfers/companion_batch_dialog.dart';
import 'package:elio/features/transfers/companion_log_screen.dart';
import 'package:elio/features/transfers/companion_progress_card.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _testApp(Widget home, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  supportedLocales: const [Locale('ru'), Locale('en')],
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: Scaffold(body: home),
);

CompanionItem _makeItem(String name, int size, {int id = 1}) => CompanionItem(
  sessionId: newCompanionId(),
  itemId: newCompanionId(),
  uri: 'content://media/external/images/media/$id',
  volume: 'external',
  mediaId: id,
  generation: 1,
  storeVersion: 'v1',
  name: name,
  mimeType: 'image/jpeg',
  size: size,
  androidApi: 33,
  sha256: 'a' * 64,
  expiresAt: DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('CompanionBatchApprovalDialog Widget Tests', () {
    testWidgets('displays batch details, items list, and accepts batch', (tester) async {
      final item1 = _makeItem('photo_1.jpg', 1024 * 500, id: 1);
      final item2 = _makeItem('photo_2.jpg', 1024 * 1024 * 2, id: 2);
      final manifest = CompanionBatchManifest(
        batchId: 'batch-test-1',
        sessionId: 'session-1234567890123456789012345678901234567890123=',
        items: [item1, item2],
        createdAt: DateTime.now().millisecondsSinceEpoch,
        senderDeviceName: 'Pixel 8 Pro',
      );

      bool? result;
      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showDialog<bool>(
                  context: context,
                  builder: (_) => CompanionBatchApprovalDialog(
                    manifest: manifest,
                    destinationPath: r'C:\Users\User\Pictures',
                    peerDeviceName: 'Pixel 8 Pro',
                  ),
                );
              },
              child: const Text('Open Dialog'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('Accept batch of Android originals?'), findsOneWidget);
      expect(find.textContaining('Pixel 8 Pro'), findsOneWidget);
      expect(find.textContaining('2 file(s)'), findsOneWidget);
      expect(find.textContaining(r'C:\Users\User\Pictures'), findsOneWidget);
      expect(find.text('photo_1.jpg'), findsOneWidget);
      expect(find.text('photo_2.jpg'), findsOneWidget);

      final acceptBtn = find.byKey(const ValueKey('batch-dialog-accept'));
      expect(acceptBtn, findsOneWidget);
      await tester.tap(acceptBtn);
      await tester.pumpAndSettle();

      expect(result, isTrue);
    });

    testWidgets('dialog rejects batch when clicking Reject all in Russian', (tester) async {
      final item1 = _makeItem('vacation.jpg', 2048, id: 1);
      final manifest = CompanionBatchManifest(
        batchId: 'batch-test-2',
        sessionId: 'session-1234567890123456789012345678901234567890123=',
        items: [item1],
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );

      bool? result;
      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showDialog<bool>(
                  context: context,
                  builder: (_) => CompanionBatchApprovalDialog(
                    manifest: manifest,
                    destinationPath: r'C:\Users\User\Downloads',
                    peerDeviceName: 'Galaxy S23',
                  ),
                );
              },
              child: const Text('Открыть'),
            ),
          ),
          locale: const Locale('ru'),
        ),
      );

      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      expect(find.text('Принять группу оригиналов с Android?'), findsOneWidget);
      expect(find.text('Отклонить все'), findsOneWidget);
      expect(find.text('Принять все'), findsOneWidget);

      final rejectBtn = find.byKey(const ValueKey('batch-dialog-reject'));
      await tester.tap(rejectBtn);
      await tester.pumpAndSettle();

      expect(result, isFalse);
    });
  });

  group('CompanionTransferProgressCard Widget Tests', () {
    testWidgets('displays progress, speed, ETA, and actions', (tester) async {
      final tracker = CompanionTransferTracker(
        totalFiles: 3,
        totalBytes: 3000,
      );
      tracker.start();
      tracker.startFile('movie.mp4', 1000);
      tracker.updateFileProgress(500);

      bool cancelCalled = false;
      bool detailsCalled = false;

      await tester.pumpWidget(
        _testApp(
          CompanionTransferProgressCard(
            tracker: tracker,
            onCancel: () => cancelCalled = true,
            onViewDetails: () => detailsCalled = true,
          ),
        ),
      );

      await tester.pump();
      expect(find.textContaining('movie.mp4'), findsOneWidget);
      expect(find.textContaining('files'), findsOneWidget);
      expect(find.text('View details'), findsOneWidget);
      expect(find.text('Cancel transfer'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('transfer-cancel-btn')));
      expect(cancelCalled, isTrue);

      await tester.tap(find.byKey(const ValueKey('transfer-view-details-btn')));
      expect(detailsCalled, isTrue);

      tracker.dispose();
    });

    testWidgets('renders without overflow in narrow 317px width, Russian, and 1.5x text scale', (tester) async {
      final tracker = CompanionTransferTracker(
        totalFiles: 5,
        totalBytes: 50000000,
      );
      tracker.start();
      tracker.startFile('very_long_file_name_video_2026.mp4', 10000000);
      tracker.updateFileProgress(5000000);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: const [Locale('ru'), Locale('en')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(317, 800),
              textScaler: TextScaler.linear(1.5),
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                child: Center(
                  child: SizedBox(
                    width: 317,
                    child: CompanionTransferProgressCard(
                      tracker: tracker,
                      onCancel: () {},
                      onViewDetails: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(CompanionTransferProgressCard), findsOneWidget);
      tracker.dispose();
    });
  });

  group('CompanionTransferLogScreen Widget Tests', () {
    testWidgets('shows session transfer logs and file items', (tester) async {
      final session = CompanionTransferLogSession(
        sessionId: 'session-123',
        peerDeviceName: 'Pixel Phone',
        startedAt: DateTime.now(),
      );

      session.add(CompanionLogEntry(
        name: 'IMG_2026.jpg',
        size: 1024 * 1024,
        status: CompanionLogStatus.success,
        timestamp: DateTime.now(),
        sha256: 'fedcba9876543210' * 4,
      ));

      await tester.pumpWidget(
        _testApp(
          CompanionTransferLogScreen(session: session),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('Transfer details'), findsOneWidget);
      expect(find.textContaining('Pixel Phone'), findsOneWidget);
      expect(find.text('IMG_2026.jpg'), findsOneWidget);
      expect(find.textContaining('Verified copy'), findsOneWidget);
      expect(find.textContaining('SHA-256:'), findsOneWidget);
    });
  });
}
