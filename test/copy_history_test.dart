import 'package:elio/core/usb/copy_history.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/features/usb/copy_history_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

CopyHistoryEntry entry({
  String name = 'photo.jpg',
  String? id = 'object-1',
  String? folder = 'DCIM / Camera',
  String? deviceId = 'phone-1',
  int? size = 10,
  bool verified = true,
  String? destination = r'C:\Users\Test\Pictures\photo.jpg',
  DateTime? at,
}) => CopyHistoryEntry(
  fileName: name,
  sourceObjectId: id,
  sourceFolder: folder,
  deviceId: deviceId,
  deviceName: 'Test phone',
  sourceSize: size,
  destinationPath: destination ?? r'C:\Users\Test\Pictures\photo.jpg',
  verified: verified,
  copiedAt: at ?? DateTime.utc(2026, 11, 11, 12),
  sourceSha256: verified ? 'a' * 64 : null,
);

UsbMedia media({
  String id = 'object-1',
  String name = 'photo.jpg',
  String folder = 'DCIM / Camera',
  int? size = 10,
}) => UsbMedia(
  id: id,
  name: name,
  size: size,
  video: false,
  folders: [
    for (final part in folder.split(' / ')) UsbFolder(id: part, name: part),
  ],
);

void main() {
  test('copy history persists duplicate filenames and metadata', () async {
    SharedPreferences.setMockInitialValues({});
    final store = CopyHistoryStore();
    await store.addAll([
      entry(id: 'object-1'),
      entry(id: 'object-2', size: 20, at: DateTime.utc(2026, 11, 11, 13)),
    ]);
    final restored = await CopyHistoryStore().load();
    expect(restored, hasLength(2));
    expect(restored.map((item) => item.fileName), ['photo.jpg', 'photo.jpg']);
    expect(restored.map((item) => item.sourceObjectId), [
      'object-1',
      'object-2',
    ]);
    expect(restored.first.sourceSha256, 'a' * 64);
    expect(restored.first.destinationPath, contains('Pictures'));
  });

  test('copy history caps retained records', () async {
    SharedPreferences.setMockInitialValues({});
    final store = CopyHistoryStore();
    await store.addAll([
      for (var i = 0; i < CopyHistoryStore.maxEntries + 5; i++)
        entry(
          id: 'object-$i',
          at: DateTime.utc(2026, 1, 1).add(Duration(minutes: i)),
        ),
    ]);
    final restored = await store.load();
    expect(restored, hasLength(CopyHistoryStore.maxEntries));
    expect(restored.first.sourceObjectId, 'object-5');
  });

  test('verified history filters by device and keeps newest first', () async {
    SharedPreferences.setMockInitialValues({});
    final store = CopyHistoryStore();
    await store.addAll([
      entry(id: 'phone-1-old', at: DateTime.utc(2026, 1, 1)),
      entry(id: 'phone-1-new', at: DateTime.utc(2026, 1, 2)),
      entry(id: 'phone-2', deviceId: 'phone-2'),
      entry(id: 'unverified', verified: false),
    ]);
    final verified = await store.verifiedForDevice('phone-1');
    expect(verified.map((item) => item.sourceObjectId), [
      'phone-1-new',
      'phone-1-old',
    ]);
  });

  test(
    'matches by object identity or folder, name and size, never name alone',
    () {
      final item = media();
      expect(matchesCopiedOriginal(entry(), item), isTrue);
      expect(matchesCopiedOriginal(entry(id: null), item), isTrue);
      expect(
        matchesCopiedOriginal(entry(id: 'object-1', name: 'renamed.jpg'), item),
        isTrue,
      );
      // A reconnecting device may expose a different object ID; the folder,
      // filename and size then provide a conservative fallback.
      expect(matchesCopiedOriginal(entry(id: 'different'), item), isTrue);
      expect(
        matchesCopiedOriginal(entry(id: 'different', folder: 'Download'), item),
        isFalse,
      );
      expect(
        matchesCopiedOriginal(entry(id: 'different', size: 999), item),
        isFalse,
      );
      expect(
        matchesCopiedOriginal(entry(id: null, folder: null), item),
        isFalse,
      );
    },
  );

  testWidgets('history dialog lists recorded transfers', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = CopyHistoryStore();
    await store.add(entry());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => CopyHistoryDialog(store: store),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    for (var i = 0; i < 100 && find.text('photo.jpg').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.textContaining('Destination:'), findsOneWidget);
    expect(find.text('Test phone · DCIM / Camera'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('malformed history entries are ignored', () async {
    SharedPreferences.setMockInitialValues({
      CopyHistoryStore.storageKey: '[{"name":"bad"},{"name":"ok","destination":"C:\\\\x","at":"2026-01-01T00:00:00Z"}]',
    });
    final restored = await CopyHistoryStore().load();
    expect(restored, hasLength(1));
    expect(restored.single.fileName, 'ok');
  });
}
