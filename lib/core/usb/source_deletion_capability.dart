import 'usb_media_provider.dart';

/// Move remains disabled unless deletion has been implemented and independently
/// verified on real hardware.
enum SourceDeletionCapability { unsupported, reportedAvailable, unverified }

SourceDeletionCapability parseSourceDeletionCapability(Object? reported) =>
    switch (reported) {
      true => SourceDeletionCapability.reportedAvailable,
      false => SourceDeletionCapability.unsupported,
      _ => SourceDeletionCapability.unverified,
    };

abstract class UsbSourceDeletionAware {
  Future<SourceDeletionCapability> sourceDeletionCapability(UsbDevice device);
}

/// Read-only, per-object observations. None constitute disposable-media
/// validation, a write grant, an atomic delete precondition or absence proof.
class UsbSourceInspection {
  const UsbSourceInspection({
    this.identityMatches = false,
    this.sizeMatches = false,
    this.reportedCanDelete,
    this.puidMappingVerified = false,
    this.kind = 'unclassified',
    this.properties = const [],
    this.error,
  });
  factory UsbSourceInspection.fromJson(
    Map<String, dynamic> value,
    UsbMedia item,
  ) => UsbSourceInspection(
    identityMatches: value['identityMatches'] == true,
    sizeMatches: item.size != null && value['size'] == item.size,
    reportedCanDelete: value['reportedCanDelete'] is bool
        ? value['reportedCanDelete'] as bool
        : null,
    puidMappingVerified: value['puidMappingVerified'] == true,
    kind: value['kind'] is String ? value['kind'] as String : 'unclassified',
    properties: ((value['properties'] as List?) ?? const [])
        .whereType<Map>()
        .map((p) => Map<String, dynamic>.from(p))
        .toList(growable: false),
  );
  final bool identityMatches, sizeMatches, puidMappingVerified;
  final bool? reportedCanDelete;
  final String kind;
  final List<Map<String, dynamic>> properties;
  final Object? error;
  bool get canConsiderDisposableValidation =>
      error == null &&
      identityMatches &&
      sizeMatches &&
      puidMappingVerified &&
      reportedCanDelete == true &&
      (kind == 'photo' || kind == 'video');
}

abstract class UsbSourceInspectionAware {
  Future<UsbSourceInspection> inspectSourceCapability(
    UsbDevice device,
    UsbMedia item,
  );
}
