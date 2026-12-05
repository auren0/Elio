import 'package:elio/core/usb/source_deletion_capability.dart';
import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:elio/core/usb/usb_move.dart';
import 'package:flutter_test/flutter_test.dart';

const item = UsbMedia(
  id: 'id',
  persistentId: 'puid',
  name: 'photo.png',
  size: 123,
  video: false,
);
Map<String, dynamic> observed() => {
  'identityMatches': true,
  'size': 123,
  'reportedCanDelete': true,
  'puidMappingVerified': true,
  'kind': 'photo',
  'properties': [],
};
void main() {
  test('an inspection error overrides otherwise positive observations', () {
    expect(
      UsbSourceInspection(
        identityMatches: true,
        sizeMatches: true,
        puidMappingVerified: true,
        reportedCanDelete: true,
        kind: 'photo',
        error: StateError('session lost'),
      ).canConsiderDisposableValidation,
      isFalse,
    );
  });
  test('per-object observations can only nominate disposable testing, never enable native Move', () {
    expect(
      UsbSourceInspection.fromJson(
        observed(),
        item,
      ).canConsiderDisposableValidation,
      isTrue,
    );
    final UsbMediaProvider provider = WindowsUsbMediaProvider();
    expect(provider, isA<UsbSourceInspectionAware>());
    expect(provider, isNot(isA<UsbValidatedMoveTransport>()));
  });
  for (final changed in [
    {'identityMatches': false},
    {'size': 124},
    {'reportedCanDelete': null},
    {'reportedCanDelete': false},
    {'puidMappingVerified': false},
    {'kind': 'container'},
  ]) {
    test('fail closed for incomplete object assessment $changed', () {
      expect(
        UsbSourceInspection.fromJson({
          ...observed(),
          ...changed,
        }, item).canConsiderDisposableValidation,
        isFalse,
      );
    });
  }
  test('missing stable identity does not launch a helper or pretend a capability failure is unsupported', () async {
    const noPuid = UsbMedia(
      id: 'id',
      name: 'photo.png',
      size: 123,
      video: false,
    );
    final result = await WindowsUsbMediaProvider(executable: 'does-not-exist')
        .inspectSourceCapability(
          const UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Test'),
          noPuid,
        );
    expect(result.error, isA<StateError>());
    expect(result.identityMatches, isFalse);
    expect(result.reportedCanDelete, isNull);
  });
  test(
    'helper inspection failures preserve their error and remain unverified',
    () async {
      final result = await WindowsUsbMediaProvider(executable: 'does-not-exist')
          .inspectSourceCapability(
            const UsbDevice(id: 'phone', name: 'Phone', manufacturer: 'Test'),
            item,
          );
      expect(result.error, isNotNull);
      expect(result.canConsiderDisposableValidation, isFalse);
    },
  );
}
