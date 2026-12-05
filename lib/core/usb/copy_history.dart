import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'usb_media_provider.dart';

String mediaFolderPath(UsbMedia item) =>
    item.folders.map((folder) => folder.name).join(' / ');

class CopyHistoryEntry {
  const CopyHistoryEntry({
    required this.fileName,
    required this.destinationPath,
    required this.verified,
    required this.copiedAt,
    this.sourceObjectId,
    this.sourceFolder,
    this.deviceId,
    this.deviceName,
    this.sourceSize,
    this.sourceSha256,
    this.video = false,
  });

  final String fileName;
  final String destinationPath;
  final bool verified;
  final DateTime copiedAt;
  final String? sourceObjectId;
  final String? sourceFolder;
  final String? deviceId;
  final String? deviceName;
  final int? sourceSize;
  final String? sourceSha256;
  final bool video;

  Map<String, dynamic> toJson() => {
    'name': fileName,
    'destination': destinationPath,
    'verified': verified,
    'at': copiedAt.toUtc().toIso8601String(),
    if (sourceObjectId != null) 'id': sourceObjectId,
    if (sourceFolder != null) 'folder': sourceFolder,
    if (deviceId != null) 'deviceId': deviceId,
    if (deviceName != null) 'device': deviceName,
    if (sourceSize != null) 'size': sourceSize,
    if (sourceSha256 != null) 'sha256': sourceSha256,
    'video': video,
  };

  static CopyHistoryEntry? fromJson(Object? value) {
    if (value is! Map) return null;
    final name = value['name'];
    final destination = value['destination'];
    final copiedAt = DateTime.tryParse(value['at']?.toString() ?? '');
    if (name is! String ||
        name.isEmpty ||
        destination is! String ||
        destination.isEmpty ||
        copiedAt == null) {
      return null;
    }
    String? optionalString(Object? value) =>
        value is String && value.isNotEmpty ? value : null;
    final size = value['size'];
    return CopyHistoryEntry(
      fileName: name,
      destinationPath: destination,
      verified: value['verified'] == true,
      copiedAt: copiedAt,
      sourceObjectId: optionalString(value['id']),
      sourceFolder: optionalString(value['folder']),
      deviceId: optionalString(value['deviceId']),
      deviceName: optionalString(value['device']),
      sourceSize: size is num ? size.toInt() : null,
      sourceSha256: optionalString(value['sha256']),
      video: value['video'] == true,
    );
  }
}

String copiedOriginalMatchKey(String folder, String name, int? size) =>
    '$folder\u0000$name\u0000${size ?? ''}';

bool matchesCopiedOriginal(CopyHistoryEntry entry, UsbMedia item) {
  final objectId = entry.sourceObjectId;
  if (objectId != null && objectId == item.id) return true;
  if (entry.fileName != item.name || entry.sourceSize != item.size) {
    return false;
  }
  final folder = mediaFolderPath(item);
  final sourceFolder = entry.sourceFolder;
  return folder.isNotEmpty &&
      sourceFolder != null &&
      copiedOriginalMatchKey(sourceFolder, entry.fileName, entry.sourceSize) ==
          copiedOriginalMatchKey(folder, item.name, item.size);
}

class CopyHistoryStore {
  CopyHistoryStore([this._preferences]);

  static const storageKey = 'usb.copyHistory.v1';
  static const maxEntries = 500;

  SharedPreferences? _preferences;

  Future<SharedPreferences> _prefs() async =>
      _preferences ??= await SharedPreferences.getInstance();

  Future<List<CopyHistoryEntry>> load() async {
    final prefs = await _prefs();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final value = jsonDecode(raw);
      if (value is! List) return [];
      final entries = <CopyHistoryEntry>[];
      for (final item in value) {
        final entry = CopyHistoryEntry.fromJson(item);
        if (entry != null) entries.add(entry);
      }
      return entries;
    } on FormatException {
      return [];
    }
  }

  Future<void> add(CopyHistoryEntry entry) => addAll([entry]);

  Future<void> addAll(Iterable<CopyHistoryEntry> additions) async {
    final entries = await load();
    entries.addAll(additions);
    if (entries.length > maxEntries) {
      entries.removeRange(0, entries.length - maxEntries);
    }
    final prefs = await _prefs();
    await prefs.setString(
      storageKey,
      jsonEncode(entries.map((entry) => entry.toJson()).toList()),
    );
  }

  Future<List<CopyHistoryEntry>> verifiedForDevice(String deviceId) async {
    final entries = await load();
    return entries.reversed
        .where((entry) => entry.verified && entry.deviceId == deviceId)
        .toList(growable: false);
  }
}
