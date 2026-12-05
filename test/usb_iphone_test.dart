import 'dart:async';
import 'dart:io';

import 'package:elio/core/usb/usb_importer.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/source_deletion_capability.dart';
import 'package:flutter/services.dart';
import 'package:elio/features/usb/usb_import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const iphone = UsbDevice(
  id: r'\\?\usb#vid_05ac&pid_12a8#phone',
  name: 'Phone',
  manufacturer: 'Apple Inc.',
  description: 'Apple iPhone',
);
const android = UsbDevice(
  id: r'\\?\usb#vid_0e8d#phone',
  name: 'Android',
  manufacturer: 'Nothing',
);
const dcim = UsbFolder(id: 'dcim', name: 'DCIM');
const album = UsbFolder(id: 'album', name: '100APPLE');
const heic = UsbMedia(
  id: 'photo',
  name: 'IMG_0001.HEIC',
  size: 4,
  video: false,
  folders: [dcim, album],
);
const mov = UsbMedia(
  id: 'video',
  name: 'IMG_0002.MOV',
  size: 3,
  video: true,
  folders: [dcim, album],
);

class IPhoneProvider implements UsbMediaProvider {
  bool locked = false;
  bool empty = false;
  bool incomplete = false;
  bool previewFailure = false;
  bool metadataScreenshot = false;
  List<UsbDevice> available = [android, iphone];
  Stream<List<int>> Function(UsbMedia)? read;
  @override
  Future<List<UsbDevice>> devices() async => available;
  @override
  Stream<UsbMedia> media(UsbDevice device) async* {
    if (locked) throw const FileSystemException('Access denied');
    if (!empty) {
      yield heic;
      yield mov;
      if (metadataScreenshot) {
        yield const UsbMedia(
          id: 'shot',
          name: 'IMG_9999.PNG',
          size: 1,
          video: false,
          captureMetadataScreenshot: true,
          captureMetadataChecked: true,
          folders: [dcim, album],
        );
      }
    }
    if (incomplete) {
      throw const UsbMediaScanIncomplete('Some iPhone items are unavailable.');
    }
  }

  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async {
    if (previewFailure) throw const FileSystemException('Preview failed');
    return null;
  }

  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) =>
      read?.call(item) ??
      Stream.value(item.id == heic.id ? [0, 1, 2, 3] : [4, 5, 6]);
}

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 150 && finder.evaluate().isEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

class IPhoneCapabilityProvider extends IPhoneProvider
    implements UsbSourceDeletionAware {
  @override
  Future<SourceDeletionCapability> sourceDeletionCapability(
    UsbDevice device,
  ) async => SourceDeletionCapability.reportedAvailable;
}

void main() {
  testWidgets(
    'iPhone generic delete support retains disabled Move and Copy fallback',
    (tester) async {
      await tester.runAsync(() async {
        final provider = IPhoneCapabilityProvider()..available = [iphone];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('All (2)'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
        expect(find.text('Copy'), findsOneWidget);
        await tester.tap(find.byTooltip('More actions'));
        await tester.pumpAndSettle();
        final move = find.ancestor(
          of: find.textContaining('reports delete support'),
          matching: find.byType(PopupMenuItem<String>),
        );
        expect(move, findsOneWidget);
        expect(tester.widget<PopupMenuItem<String>>(move).enabled, isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      });
    },
  );
  testWidgets(
    'iPhone embedded screenshot appears in Screenshots and Photos with stable totals',
    (tester) async {
      await tester.runAsync(() async {
        final provider = IPhoneProvider()
          ..available = [iphone]
          ..metadataScreenshot = true;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('All (3)'));
        await tester.tap(find.text('Screenshots (1)'));
        await tester.pumpAndSettle();
        expect(find.text('IMG_9999.PNG'), findsOneWidget);
        expect(find.text('Photos (2)'), findsOneWidget);
        expect(find.text('IMG_0001.HEIC'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    },
  );
  test('recognizes iPhone and iPad identities without classifying Android as Apple', () {
    expect(iphone.isAppleMobile, isTrue);
    expect(android.isAppleMobile, isFalse);
    expect(
      const UsbDevice(
        id: 'USB#VID_05AC&PID_12A8',
        name: 'Custom',
        manufacturer: '',
      ).isAppleMobile,
      isTrue,
    );
    expect(
      const UsbDevice(
        id: 'unknown',
        name: 'Personal iPhone',
        manufacturer: '',
      ).isAppleMobile,
      isTrue,
    );
    expect(
      const UsbDevice(
        id: 'unknown',
        name: 'Camera',
        manufacturer: 'Apple',
      ).isAppleMobile,
      isFalse,
    );
  });

  testWidgets(
    'chooses iPhone, explains conversion, and displays HEIC and MOV',
    (tester) async {
      await tester.runAsync(() async {
        final provider = IPhoneProvider();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('Phone'));
        expect(find.text('Choose a connected device'), findsOneWidget);
        await tester.tap(find.text('Phone'));
        await tester.pump();
        await waitFor(tester, find.text('IMG_0001.HEIC'));
        expect(find.text('IMG_0002.MOV'), findsOneWidget);
        expect(
          find.textContaining('The iPhone may convert files'),
          findsOneWidget,
        );
        expect(find.text('Photos (1)'), findsOneWidget);
        expect(find.text('Videos (1)'), findsOneWidget);
        expect(find.text('Screenshots (0)'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    },
  );

  testWidgets('explains locked or untrusted iPhone and recovers after reload', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = IPhoneProvider()..locked = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('Phone'));
      await tester.tap(find.text('Phone'));
      await tester.pump();
      await waitFor(
        tester,
        find.textContaining('Could not access iPhone media'),
      );
      expect(find.textContaining('tap Trust or Allow'), findsOneWidget);
      provider.locked = false;
      await tester.tap(find.text('Reload media'));
      await tester.pump();
      await waitFor(tester, find.text('IMG_0001.HEIC'));
      expect(
        find.textContaining('Could not access iPhone media'),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('explains iPhone with no accessible media', (tester) async {
    await tester.runAsync(() async {
      final provider = IPhoneProvider()..empty = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('Phone'));
      await tester.tap(find.text('Phone'));
      await tester.pump();
      await waitFor(
        tester,
        find.textContaining('No accessible media. Unlock the iPhone'),
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('provides driver guidance if Windows finds no phone', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = IPhoneProvider()..available = [];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(
        tester,
        find.textContaining('install the Apple Devices app'),
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets(
    'keeps accessible iPhone media after partial scan or preview error',
    (tester) async {
      await tester.runAsync(() async {
        final provider = IPhoneProvider()
          ..incomplete = true
          ..previewFailure = true;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: UsbImportScreen(provider: provider)),
          ),
        );
        await waitFor(tester, find.text('Phone'));
        await tester.tap(find.text('Phone'));
        await tester.pump();
        await waitFor(
          tester,
          find.text('Media scan stopped. Some items may be missing.'),
        );
        await waitFor(
          tester,
          find.textContaining('Some previews could not be loaded'),
        );
        expect(find.text('IMG_0001.HEIC'), findsOneWidget);
        final card = find
            .ancestor(
              of: find.text('IMG_0001.HEIC'),
              matching: find.byType(Card),
            )
            .first;
        await tester.tap(
          find.descendant(of: card, matching: find.byType(Checkbox)),
        );
        await tester.pump();
        expect(find.text('1 selected · 2 items'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    },
  );

  testWidgets('iPhone screenshot tab explains a zero detected count', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final provider = IPhoneProvider()..available = [iphone];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: UsbImportScreen(provider: provider)),
        ),
      );
      await waitFor(tester, find.text('All (2)'));
      await tester.tap(find.text('Screenshots (0)'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Some iPhone screenshots cannot be identified over USB.',
        ),
        findsOneWidget,
      );
      expect(find.text('Photos (1)'), findsOneWidget);
      expect(find.text('All (2)'), findsOneWidget);
      await tester.tap(find.text('All (2)'));
      await tester.pumpAndSettle();
      expect(find.text('IMG_0001.HEIC'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test(
    'streams HEIC and MOV unchanged, avoids collisions, and handles disconnect',
    () async {
      final folder = await Directory.systemTemp.createTemp('elio_iphone_');
      try {
        final existing = File('${folder.path}/IMG_0001.HEIC');
        await existing.writeAsString('existing');
        final provider = IPhoneProvider();
        final result = await UsbImporter(provider).import(
          device: iphone,
          items: [heic, mov],
          destination: folder,
          cancellation: UsbImportCancellation(),
        );
        expect(await existing.readAsString(), 'existing');
        expect(await result[0].readAsBytes(), [0, 1, 2, 3]);
        expect(await result[1].readAsBytes(), [4, 5, 6]);
        expect(result[0].uri.pathSegments.last, 'IMG_0001 (1).HEIC');
        provider.read = (item) => item.id == heic.id
            ? Stream.value([0, 1, 2, 3])
            : Stream.error(const FileSystemException('disconnected'));
        await expectLater(
          UsbImporter(provider).import(
            device: iphone,
            items: [heic, mov],
            destination: folder,
            cancellation: UsbImportCancellation(),
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(await File('${folder.path}/IMG_0001 (2).HEIC').readAsBytes(), [
          0,
          1,
          2,
          3,
        ]);
        expect(await File('${folder.path}/IMG_0002 (1).MOV').exists(), isFalse);
      } finally {
        await folder.delete(recursive: true);
      }
    },
  );

  test('cancels an iPhone read and removes only the partial file', () async {
    final folder = await Directory.systemTemp.createTemp('elio_iphone_cancel_');
    final started = Completer<void>();
    final stream = StreamController<List<int>>(onListen: started.complete);
    try {
      final provider = IPhoneProvider()..read = (_) => stream.stream;
      final cancellation = UsbImportCancellation();
      final result = UsbImporter(provider).import(
        device: iphone,
        items: [heic],
        destination: folder,
        cancellation: cancellation,
      );
      final failure = expectLater(result, throwsA(isA<UsbImportCancelled>()));
      await started.future;
      stream.add([0, 1]);
      cancellation.cancel();
      await failure.timeout(const Duration(seconds: 5));
      expect(await folder.list().toList(), isEmpty);
    } finally {
      await stream.close();
      await folder.delete(recursive: true);
    }
  });
}
