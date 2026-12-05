/// Platform-neutral source asset abstraction bridging Android MediaStore and iOS PhotoKit.
library;

/// Supported mobile operating system platforms for Move operations.
enum MovePlatform { android, ios, unknown }

/// Component breakdown for multi-part assets (Live Photos, RAW+JPEG, adjustment sidecars).
class MoveAssetComponent {
  const MoveAssetComponent({
    required this.name,
    required this.mimeType,
    required this.size,
    required this.sha256,
    required this.isPrimary,
  });

  final String name;
  final String mimeType;
  final int size;
  final String sha256;
  final bool isPrimary;

  Map<String, dynamic> toJson() => {
    'name': name,
    'mimeType': mimeType,
    'size': size,
    'sha256': sha256,
    'isPrimary': isPrimary,
  };

  factory MoveAssetComponent.fromJson(Map<String, dynamic> json) =>
      MoveAssetComponent(
        name: json['name'] as String,
        mimeType: json['mimeType'] as String,
        size: json['size'] as int,
        sha256: json['sha256'] as String,
        isPrimary: json['isPrimary'] as bool? ?? true,
      );
}

/// Comprehensive cross-platform representation of an original media asset.
class MoveSourceAsset {
  const MoveSourceAsset({
    required this.platform,
    required this.identifier,
    required this.name,
    required this.mimeType,
    required this.size,
    required this.sha256,
    this.generation,
    this.components = const [],
    this.isLivePhoto = false,
    this.isEdited = false,
    this.isCloudPlaceholder = false,
  });

  /// Operating system origin of the source asset.
  final MovePlatform platform;

  /// Stable platform identifier:
  /// - Android: content URI (content://media/external/images/media/42)
  /// - iOS: PhotoKit localIdentifier (e.g. 9F924D80-A0E4-4823-B2B7-6F78248FEA80/L0/001)
  final String identifier;

  /// Primary filename as presented to the user.
  final String name;

  /// Primary MIME type (e.g. image/heic, video/quicktime).
  final String mimeType;

  /// Combined size in bytes of all asset components.
  final int size;

  /// Declared SHA-256 of the primary master resource.
  final String sha256;

  /// Android MediaStore GENERATION_MODIFIED (null on iOS).
  final int? generation;

  /// All physical file components comprising this asset.
  /// For Android: exactly 1 component.
  /// For iOS Live Photo: 2 components (still image + paired video).
  /// For iOS with edits: additional .AAE adjustment sidecar component.
  final List<MoveAssetComponent> components;

  /// True if this asset is an Apple Live Photo or Android Motion Photo.
  final bool isLivePhoto;

  /// True if this asset contains non-destructive edits/adjustments.
  final bool isEdited;

  /// True if the original master is in cloud storage (iCloud / Google Photos) and not locally cached.
  final bool isCloudPlaceholder;

  /// Validates whether this asset has all components accounted for prior to Move.
  bool get isReadyForMove {
    if (isCloudPlaceholder) return false;
    if (components.isEmpty) return false;
    if (isLivePhoto && components.length < 2) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
    'platform': platform.name,
    'identifier': identifier,
    'name': name,
    'mimeType': mimeType,
    'size': size,
    'sha256': sha256,
    if (generation != null) 'generation': generation,
    'components': components.map((c) => c.toJson()).toList(),
    'isLivePhoto': isLivePhoto,
    'isEdited': isEdited,
    'isCloudPlaceholder': isCloudPlaceholder,
  };

  factory MoveSourceAsset.fromJson(Map<String, dynamic> json) =>
      MoveSourceAsset(
        platform: MovePlatform.values.byName(json['platform'] as String),
        identifier: json['identifier'] as String,
        name: json['name'] as String,
        mimeType: json['mimeType'] as String,
        size: json['size'] as int,
        sha256: json['sha256'] as String,
        generation: json['generation'] as int?,
        components: ((json['components'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(MoveAssetComponent.fromJson)
            .toList(),
        isLivePhoto: json['isLivePhoto'] as bool? ?? false,
        isEdited: json['isEdited'] as bool? ?? false,
        isCloudPlaceholder: json['isCloudPlaceholder'] as bool? ?? false,
      );
}
