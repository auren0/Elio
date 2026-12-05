import 'usb_media_provider.dart';

final _heicExtension = RegExp(r'\.(heic|heif)$', caseSensitive: false);
final _fileExtension = RegExp(r'\.([a-zA-Z0-9]{1,8})$');
final _reservedWindowsName = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
  caseSensitive: false,
);

String _baseName(String value) => value.split(RegExp(r'[/\\]')).last;

bool isHeicMediaName(String name) {
  final base = _baseName(name).trim();
  return base.length > 5 && _heicExtension.hasMatch(base);
}

bool isHeicMedia(UsbMedia item) => !item.video && isHeicMediaName(item.name);

/// Produces a collision-safe local filename without trusting device paths.
String sanitizeExternalMediaName(
  String original, {
  String fallbackExtension = '.heic',
}) {
  final base = _baseName(original);
  final match = _fileExtension.firstMatch(base);
  final candidate = match?.group(0) ?? '';
  final extension = _heicExtension.hasMatch(candidate)
      ? candidate.toLowerCase()
      : fallbackExtension.toLowerCase();
  var stem = match == null ? base : base.substring(0, match.start);
  stem = stem
      .replaceAll(RegExp(r'[^A-Za-z0-9 ._-]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .replaceAll(RegExp(r'^[. ]+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (stem.isEmpty || stem == '.' || stem == '..') stem = 'image';
  if (stem.length > 64) stem = stem.substring(0, 64).trimRight();
  if (stem.isEmpty) stem = 'image';
  if (_reservedWindowsName.hasMatch(stem)) stem = 'image_$stem';
  return '$stem$extension';
}
