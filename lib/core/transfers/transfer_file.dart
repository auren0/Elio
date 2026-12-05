import 'dart:convert';

/// Untrusted metadata must pass this validation before it reaches storage.
class TransferFile {
  TransferFile({required this.name, required this.size, required this.sha256}) {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\') ||
        name.codeUnits.any((c) => c < 32 || c == 127) ||
        name.endsWith('.') ||
        name.endsWith(' ') ||
        name.contains(':') ||
        RegExp(r'[<>"|?*]').hasMatch(name) ||
        utf8.encode(name).length > 255 ||
        RegExp(
          r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
          caseSensitive: false,
        ).hasMatch(name)) {
      throw const FormatException('Unsafe file name');
    }
    if (size < 0) throw const FormatException('Invalid file size');
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256)) {
      throw const FormatException('Invalid SHA-256 digest');
    }
  }

  final String name;
  final int size;
  final String sha256;
}
