import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:elio/core/usb/usb_importer.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/usb_read_shutdown.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const phone = UsbDevice(id: 'test', name: 'Test', manufacturer: 'fixture');
const media = UsbMedia(
  id: 'large',
  name: 'large.mov',
  size: 4 * 1024 * 1024,
  video: true,
);
final chunk = Uint8List(64 * 1024);

class Source implements UsbMediaProvider {
  int reads = 0;
  Stream<List<int>> Function(int read)? stream;
  @override
  Future<List<UsbDevice>> devices() async => [phone];
  @override
  Stream<UsbMedia> media(UsbDevice device) => const Stream.empty();
  @override
  Future<Uint8List?> thumbnail(UsbDevice device, UsbMedia item) async => null;
  @override
  Stream<List<int>> original(UsbDevice device, UsbMedia item) {
    reads++;
    return stream?.call(reads) ?? Stream.fromIterable(List.filled(64, chunk));
  }
}

void main() {
  test('already-exited helper remains clean if its stdin has closed', () async {
    expect(
      await stopUsbRead(
        exitCode: Future.value(0),
        signal: () async => throw StateError('pipe closed'),
        terminate: () => fail('Completed helper must not be killed'),
      ),
      UsbReadCleanup.complete,
    );
  });
  for (final verifying in [false, true]) {
    test(
      'waits for the original cancellation future, verification=$verifying',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'elio_cleanup_gate_',
        );
        final listening = Completer<void>(), shutdown = Completer<void>();
        final stream = StreamController<List<int>>(
          onListen: listening.complete,
          onCancel: () => shutdown.future,
        );
        final provider = Source()
          ..stream = (read) => verifying && read == 1
              ? Stream.fromIterable(List.filled(64, chunk))
              : stream.stream;
        final token = UsbImportCancellation();
        var finished = false;
        final operation = UsbImporter(provider).copyOne(
          device: phone,
          item: media,
          destination: root,
          cancellation: token,
        );
        final checked = expectLater(
          operation.whenComplete(() => finished = true),
          throwsA(isA<UsbImportCancelled>()),
        );
        try {
          await listening.future;
          token.cancel();
          // Flush asynchronous cleanup. It must still be waiting for the same
          // first cancellation future, not the iterator's second no-op cancel.
          await Future<void>.delayed(Duration.zero);
          expect(finished, isFalse);
          shutdown.complete();
          await checked;
          expect(await root.list().toList(), isEmpty);
        } finally {
          if (!shutdown.isCompleted) shutdown.complete();
          await stream.close();
          await root.delete(recursive: true);
        }
      },
    );
  }
  for (final code in [0, usbReadCancelledClean, usbReadCancelledAborted, 1]) {
    test(
      'helper exit $code distinguishes clean resource closure from abort',
      () async {
        var killed = false;
        final result = await stopUsbRead(
          exitCode: Future.value(code),
          signal: () async {},
          terminate: () => killed = true,
        );
        expect(
          result,
          code == 0 || code == usbReadCancelledClean
              ? UsbReadCleanup.complete
              : UsbReadCleanup.aborted,
        );
        expect(killed, isFalse);
      },
    );
  }
  test(
    'stalled helper signaling and termination both have deadlines',
    () async {
      var killed = 0;
      final exit = Completer<int>();
      final signal = Completer<void>();
      expect(
        await stopUsbRead(
          exitCode: exit.future,
          signal: () => signal.future,
          terminate: () => killed++,
          grace: const Duration(milliseconds: 10),
          terminationDeadline: const Duration(milliseconds: 10),
        ),
        UsbReadCleanup.unresponsive,
      );
      expect(killed, 1);
      signal.complete();
      exit.complete(1);
    },
  );
  test(
    'forced shutdown waits for confirmed exit without waiting forever',
    () async {
      final exit = Completer<int>();
      expect(
        await stopUsbRead(
          exitCode: exit.future,
          signal: () async => throw StateError('closed pipe'),
          terminate: () => exit.complete(-1),
        ),
        UsbReadCleanup.terminated,
      );
    },
  );
  test('failed termination does not escape or hang shutdown', () async {
    final exit = Completer<int>();
    expect(
      await stopUsbRead(
        exitCode: exit.future,
        signal: () async => throw StateError('closed pipe'),
        terminate: () => throw StateError('kill rejected'),
        terminationDeadline: const Duration(milliseconds: 10),
      ),
      UsbReadCleanup.unresponsive,
    );
    exit.complete(-1);
  });
  test('incomplete cleanup message is localized', () {
    const text =
        'Copy cancelled. USB cleanup was incomplete. If media cannot be read, unlock or reconnect the phone, then refresh.';
    expect(const AppLocalizations(Locale('ru')).text(text), isNot(text));
    expect(const AppLocalizations(Locale('en')).text(text), text);
  });

  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('elio_cancel_fixture_');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });
  Future<UsbCopyResult> copy(
    Source provider,
    UsbImportCancellation token, {
    void Function(int)? progress,
  }) => UsbImporter(provider).copyOne(
    device: phone,
    item: media,
    destination: directory,
    cancellation: token,
    onProgress: progress,
  );

  for (final boundary in [
    0,
    chunk.length,
    media.size! - chunk.length,
    media.size!,
  ]) {
    test(
      'cancellation at byte $boundary leaves no completed or partial file',
      () async {
        final token = UsbImportCancellation();
        final provider = Source();
        if (boundary == 0) token.cancel();
        await expectLater(
          copy(
            provider,
            token,
            progress: (bytes) {
              if (bytes >= boundary) token.cancel();
            },
          ),
          throwsA(isA<UsbImportCancelled>()),
        );
        expect(await directory.list().toList(), isEmpty);
      },
    );
  }
  test(
    'cancellation before the first pending chunk interrupts the stream',
    () async {
      final listening = Completer<void>();
      var cancelled = false;
      final stream = StreamController<List<int>>(
        onListen: listening.complete,
        onCancel: () {
          cancelled = true;
        },
      );
      final provider = Source()..stream = (_) => stream.stream;
      final token = UsbImportCancellation();
      final operation = copy(provider, token);
      final check = expectLater(operation, throwsA(isA<UsbImportCancelled>()));
      await listening.future;
      token.cancel();
      await check;
      expect(cancelled, isTrue);
      expect(await directory.list().toList(), isEmpty);
      await stream.close();
    },
  );
  test(
    'cancellation during independent verification never publishes a copy',
    () async {
      final verifying = Completer<void>();
      final stream = StreamController<List<int>>(onListen: verifying.complete);
      final provider = Source()
        ..stream = (read) => read == 1
            ? Stream.fromIterable(List.filled(64, chunk))
            : stream.stream;
      final token = UsbImportCancellation();
      final operation = copy(provider, token);
      final check = expectLater(operation, throwsA(isA<UsbImportCancelled>()));
      await verifying.future;
      stream.add(chunk);
      token.cancel();
      await check;
      expect(await directory.list().toList(), isEmpty);
      await stream.close();
    },
  );
  test('cancellation wins a simultaneous disconnect error', () async {
    final ready = Completer<void>();
    final stream = StreamController<List<int>>(onListen: ready.complete);
    final token = UsbImportCancellation();
    final operation = copy(Source()..stream = (_) => stream.stream, token);
    final check = expectLater(operation, throwsA(isA<UsbImportCancelled>()));
    await ready.future;
    stream.addError(const FileSystemException('disconnected'));
    token.cancel();
    await check;
    expect(await directory.list().toList(), isEmpty);
    await stream.close();
  });
  test(
    'repeated cancellations allow a later independently verified copy',
    () async {
      final provider = Source();
      for (var attempt = 0; attempt < 3; attempt++) {
        final token = UsbImportCancellation();
        await expectLater(
          copy(provider, token, progress: (_) => token.cancel()),
          throwsA(isA<UsbImportCancelled>()),
        );
        expect(await directory.list().toList(), isEmpty);
      }
      final result = await copy(provider, UsbImportCancellation());
      expect(result.sourceVerified, isTrue);
      expect(await result.file.length(), media.size);
      expect(await directory.list().length, 1);
      expect(
        provider.reads,
        5,
      ); // Three interrupted reads and two verified reads.
    },
  );
}
