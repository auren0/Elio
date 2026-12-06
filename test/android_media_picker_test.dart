import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:elio/features/transfers/android_media_picker.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  supportedLocales: const [Locale('ru'), Locale('en')],
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: child,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final kTransparentPng = Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
    0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
    0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]);

  final mockPhotoItem = {
    'token': 'tok_photo_1',
    'sessionId': 'sess_1',
    'uri': 'content://media/external/images/media/101',
    'name': 'IMG_20261120_001.jpg',
    'mimeType': 'image/jpeg',
    'size': 4 * 1024 * 1024,
    'duration': 0,
    'dateAdded': 1763590000,
    'mediaId': 101,
    'volume': 'external',
    'generation': 12,
    'storeVersion': 'v1',
    'expiresAt': DateTime.now().millisecondsSinceEpoch + 600000,
  };

  final mockVideoItem = {
    'token': 'tok_video_1',
    'sessionId': 'sess_1',
    'uri': 'content://media/external/video/media/202',
    'name': 'VID_20261120_002.mp4',
    'mimeType': 'video/mp4',
    'size': 25 * 1024 * 1024,
    'duration': 125000, // 2:05
    'dateAdded': 1763591000,
    'mediaId': 202,
    'volume': 'external',
    'generation': 14,
    'storeVersion': 'v1',
    'expiresAt': DateTime.now().millisecondsSinceEpoch + 600000,
  };

  group('AndroidMediaItem model', () {
    test('parses and formats duration and size', () {
      final photo = AndroidMediaItem.fromMap(mockPhotoItem);
      expect(photo.isImage, isTrue);
      expect(photo.isVideo, isFalse);
      expect(photo.formattedDuration, isEmpty);
      expect(photo.formattedSize, '4.0 MB');

      final video = AndroidMediaItem.fromMap(mockVideoItem);
      expect(video.isImage, isFalse);
      expect(video.isVideo, isTrue);
      expect(video.formattedDuration, '2:05');
      expect(video.formattedSize, '25.0 MB');
    });

    test('formats hours in duration for long videos', () {
      final longVideo = AndroidMediaItem.fromMap({
        ...mockVideoItem,
        'duration': 3665000, // 1:01:05
      });
      expect(longVideo.formattedDuration, '1:01:05');
    });
  });

  group('AndroidMediaGalleryPicker Widget', () {
    late MethodChannel testChannel;

    setUp(() {
      testChannel = const MethodChannel('test/android_companion');
      CompanionThumbnailManager.instance.clear();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, null);
    });

    testWidgets('loads media, filters by Photos and Videos, and formats duration badge', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': false};
        }
        if (call.method == 'queryMedia') {
          return [mockPhotoItem, mockVideoItem];
        }
        if (call.method == 'thumbnail') {
          return kTransparentPng;
        }
        return null;
      });

      await tester.pumpWidget(
        _wrap(
          AndroidMediaGalleryPicker(channel: testChannel),
          locale: const Locale('en'),
        ),
      );
      await tester.pumpAndSettle();

      // Check header counts
      expect(find.text('All (2)'), findsOneWidget);
      expect(find.text('Photos (1)'), findsOneWidget);
      expect(find.text('Videos (1)'), findsOneWidget);

      // Both items visible initially
      expect(find.byType(InkWell), findsWidgets);
      expect(find.text('2:05'), findsOneWidget); // Video duration badge

      // Switch to Photos
      await tester.tap(find.text('Photos (1)'));
      await tester.pumpAndSettle();
      expect(find.text('2:05'), findsNothing); // Video filtered out

      // Switch to Videos
      await tester.tap(find.text('Videos (1)'));
      await tester.pumpAndSettle();
      expect(find.text('2:05'), findsOneWidget); // Video visible

      // Switch back to All
      await tester.tap(find.text('All (2)'));
      await tester.pumpAndSettle();
      expect(find.text('2:05'), findsOneWidget);
    });

    testWidgets('multi-selection toggles checkmarks and preserves selection order', (tester) async {
      List<String>? confirmedTokens;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': false};
        }
        if (call.method == 'queryMedia') {
          return [mockPhotoItem, mockVideoItem];
        }
        if (call.method == 'thumbnail') {
          return kTransparentPng;
        }
        if (call.method == 'confirmSelection') {
          confirmedTokens = (call.arguments as Map)['tokens']?.cast<String>();
          return [mockVideoItem, mockPhotoItem];
        }
        return null;
      });

      await tester.pumpWidget(
        _wrap(
          AndroidMediaGalleryPicker(channel: testChannel),
          locale: const Locale('en'),
        ),
      );
      await tester.pumpAndSettle();

      // Select second item (video) first
      final videoTile = find.byKey(const ValueKey('media-tile-tok_video_1'));
      expect(videoTile, findsOneWidget);
      await tester.tap(videoTile);
      await tester.pumpAndSettle();
      expect(find.text('Selected: 1 / 100'), findsOneWidget);
      expect(find.text('1'), findsOneWidget); // Order number 1 on video

      // Select first item (photo) second
      final photoTile = find.byKey(const ValueKey('media-tile-tok_photo_1'));
      expect(photoTile, findsOneWidget);
      await tester.tap(photoTile);
      await tester.pumpAndSettle();
      expect(find.text('Selected: 2 / 100'), findsOneWidget);
      expect(find.text('2'), findsOneWidget); // Order number 2 on photo

      // Tap confirm button
      final confirmBtn = find.byKey(const ValueKey('confirm-selection-button'));
      expect(confirmBtn, findsOneWidget);
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      // Confirmed tokens order must be video then photo!
      expect(confirmedTokens, ['tok_video_1', 'tok_photo_1']);
    });

    testWidgets('preview dialog opens, displays metadata, and toggles selection', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': false};
        }
        if (call.method == 'queryMedia') {
          return [mockVideoItem];
        }
        if (call.method == 'thumbnail') {
          return kTransparentPng;
        }
        return null;
      });

      await tester.pumpWidget(
        _wrap(
          AndroidMediaGalleryPicker(channel: testChannel),
          locale: const Locale('ru'),
        ),
      );
      await tester.pumpAndSettle();

      // Tap preview button on the tile
      final previewIcon = find.byIcon(FluentIcons.full_screen_maximize_24_regular);
      expect(previewIcon, findsOneWidget);
      await tester.tap(previewIcon);
      await tester.pumpAndSettle();

      // Verify preview dialog content in Russian
      expect(find.text('VID_20261120_002.mp4'), findsOneWidget);
      expect(find.text('Размер: 25.0 MB'), findsOneWidget);
      expect(find.text('Тип: video/mp4'), findsOneWidget);
      expect(find.text('Длительность: 2:05'), findsOneWidget);
      expect(find.text('Выбрать элемент'), findsOneWidget);

      // Toggle selection inside preview dialog
      final toggleBtn = find.byKey(const ValueKey('preview-toggle-button'));
      await tester.tap(toggleBtn);
      await tester.pumpAndSettle();
      expect(find.text('Снять выбор с элемента'), findsOneWidget);

      // Close preview dialog
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();

      // Verify item remains selected in gallery
      expect(find.text('Выбрано: 1 из 100'), findsOneWidget);
    });

    testWidgets('partial permission banner displays and requests permission', (tester) async {
      var requested = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': true};
        }
        if (call.method == 'queryMedia') {
          return [mockPhotoItem];
        }
        if (call.method == 'requestPermissions') {
          requested = true;
          return {'granted': true, 'partial': false};
        }
        return null;
      });

      await tester.pumpWidget(
        _wrap(
          AndroidMediaGalleryPicker(channel: testChannel),
          locale: const Locale('en'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Showing photos allowed by system. Tap to select more.'), findsOneWidget);
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      expect(requested, isTrue);
    });

    testWidgets('empty state displays when no media matches', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': false};
        }
        if (call.method == 'queryMedia') {
          return [];
        }
        return null;
      });

      await tester.pumpWidget(
        _wrap(
          AndroidMediaGalleryPicker(channel: testChannel),
          locale: const Locale('ru'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Медиафайлы не найдены.'), findsOneWidget);
    });

    testWidgets('lists photos and videos together, newest first, and refreshes on events and resume', (tester) async {
      var queries = 0;
      final fresh = {
        ...mockVideoItem,
        'token': 'tok_video_new',
        'mediaId': 303,
        'name': 'VID_NEW.mp4',
        'dateAdded': 1763599000,
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': false};
        }
        if (call.method == 'queryMedia') {
          queries++;
          // Phone order: all photos first, then videos.
          return queries == 1
              ? [mockPhotoItem, mockVideoItem]
              : [mockPhotoItem, mockVideoItem, fresh];
        }
        if (call.method == 'thumbnail') return kTransparentPng;
        return null;
      });
      const events = MethodChannel('test/android_companion_events');
      await tester.pumpWidget(
        _wrap(AndroidMediaGalleryPicker(channel: testChannel, eventsChannel: events)),
      );
      await tester.pumpAndSettle();
      expect(find.text('All (2)'), findsOneWidget);
      // Newest first even though the video came from the second list.
      expect(
        tester.getTopLeft(find.text('2:05')).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(GridView)).dy + 400),
      );

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeMethodCall(const MethodCall('mediaChanged')),
        (_) {},
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(queries, 2);
      expect(find.text('All (3)'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(queries, 3);
    });

    testWidgets('a refresh keeps the selection of media that is still there', (tester) async {
      var queries = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
        if (call.method == 'checkPermissions') {
          return {'granted': true, 'partial': false};
        }
        if (call.method == 'queryMedia') {
          queries++;
          return [mockPhotoItem, mockVideoItem];
        }
        if (call.method == 'thumbnail') return kTransparentPng;
        return null;
      });
      await tester.pumpWidget(
        _wrap(AndroidMediaGalleryPicker(
          channel: testChannel,
          eventsChannel: const MethodChannel('test/android_companion_events2'),
        )),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-tile-tok_photo_1')));
      await tester.pumpAndSettle();
      expect(find.text('Selected: 1 / 100'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(queries, 2);
      expect(find.text('Selected: 1 / 100'), findsOneWidget);
    });
  });
}
