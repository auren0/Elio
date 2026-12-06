import 'dart:ffi';
import 'dart:io';

/// Keeps a published file from being written, truncated, renamed or deleted
/// by any process while it is held, and lets this process read it.
///
/// Windows: the file is opened through `CreateFileW` with share mode
/// `FILE_SHARE_READ` only. Every later open for writing or deleting (also a
/// rename, which needs DELETE access) then fails with a sharing violation,
/// for all users including administrators. Dart's own `File.open` cannot do
/// this: it always shares write access, and a byte-range lock does not stop
/// another process from truncating the file (measured on Windows 11).
///
/// Other platforms: an exclusive advisory lock, which only cooperating
/// programs respect. [isEnforced] tells which one is in effect.
class DestinationHold {
  DestinationHold._(this.path, this._release, this.isEnforced);

  final String path;
  final bool isEnforced;
  void Function()? _release;

  bool get isHeld => _release != null;

  /// Throws [FileSystemException] when the file is missing or cannot be
  /// opened exclusively (for example another program is writing it).
  static Future<DestinationHold> acquire(String path) async {
    if (Platform.isWindows) {
      final handle = _Win32.openDenyWrite(path);
      return DestinationHold._(path, () => _Win32.close(handle), true);
    }
    final file = await File(path).open();
    try {
      await file.lock(FileLock.exclusive);
    } catch (_) {
      await file.close();
      rethrow;
    }
    return DestinationHold._(path, () {
      file.closeSync();
    }, false);
  }

  void release() {
    final release = _release;
    _release = null;
    release?.call();
  }
}

abstract final class _Win32 {
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final _createFile = _kernel32.lookupFunction<
    IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32,
        Uint32, IntPtr),
    int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int, int)
  >('CreateFileW', isLeaf: true);
  static final _getLastError = _kernel32
      .lookupFunction<Uint32 Function(), int Function()>(
        'GetLastError',
        isLeaf: true,
      );
  static final _closeHandle = _kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  static final _getProcessHeap = _kernel32
      .lookupFunction<IntPtr Function(), int Function()>('GetProcessHeap');
  static final _heapAlloc = _kernel32.lookupFunction<
    Pointer<Uint16> Function(IntPtr, Uint32, IntPtr),
    Pointer<Uint16> Function(int, int, int)
  >('HeapAlloc');
  static final _heapFree = _kernel32.lookupFunction<
    Int32 Function(IntPtr, Uint32, Pointer<Uint16>),
    int Function(int, int, Pointer<Uint16>)
  >('HeapFree');

  static const _genericRead = 0x80000000;
  static const _fileShareRead = 0x00000001;
  static const _openExisting = 3;
  static const _fileAttributeNormal = 0x80;
  static const _invalidHandle = -1;

  static int openDenyWrite(String path) {
    final units = path.codeUnits;
    final heap = _getProcessHeap();
    final name = _heapAlloc(heap, 0, (units.length + 1) * 2);
    if (name.address == 0) {
      throw FileSystemException('Out of memory', path);
    }
    try {
      for (var i = 0; i < units.length; i++) {
        name[i] = units[i];
      }
      name[units.length] = 0;
      final handle = _createFile(
        name,
        _genericRead,
        _fileShareRead,
        nullptr,
        _openExisting,
        _fileAttributeNormal,
        0,
      );
      if (handle == _invalidHandle) {
        final code = _getLastError();
        throw FileSystemException(
          'Cannot hold the file',
          path,
          OSError(_describe(code), code),
        );
      }
      return handle;
    } finally {
      _heapFree(heap, 0, name);
    }
  }

  static String _describe(int code) => switch (code) {
    2 || 3 => 'not found',
    5 => 'access denied',
    32 => 'in use by another program',
    _ => 'error $code',
  };

  static void close(int handle) => _closeHandle(handle);
}
