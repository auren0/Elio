import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// The temporary file lives on the destination volume. These operations fail
// if the target already exists, including when another process creates it.
Future<bool> commitCopy(File temporary, File target) async {
  if (Platform.isWindows) {
    final kernel = DynamicLibrary.open('kernel32.dll');
    final move = kernel
        .lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Utf16>),
          int Function(Pointer<Utf16>, Pointer<Utf16>)
        >('MoveFileW');
    final lastError = kernel.lookupFunction<Uint32 Function(), int Function()>(
      'GetLastError',
    );
    final from = temporary.path.toNativeUtf16();
    final to = target.path.toNativeUtf16();
    try {
      if (move(from, to) != 0) return true;
      final code = lastError();
      if (code == 80 || code == 183) return false;
      throw FileSystemException(
        'Could not finalize copy',
        target.path,
        OSError('', code),
      );
    } finally {
      calloc.free(from);
      calloc.free(to);
    }
  }
  // A hard link provides an atomic, no-replace publication on POSIX systems.
  final libc = DynamicLibrary.process();
  final link = libc
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Utf8>)
      >('link');
  final from = temporary.path.toNativeUtf8();
  final to = target.path.toNativeUtf8();
  try {
    if (link(from, to) == 0) {
      await temporary.delete();
      return true;
    }
    if (await target.exists()) return false;
    throw FileSystemException('Could not finalize copy', target.path);
  } finally {
    calloc.free(from);
    calloc.free(to);
  }
}
