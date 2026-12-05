import 'package:elio/core/usb/usb_media_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('duration metadata is validated and formatted without invention', () {
    expect(parseUsbDuration(null), isNull);
    expect(parseUsbDuration(-1), isNull);
    expect(parseUsbDuration(0), isNull);
    expect(parseUsbDuration('1200'), isNull);
    expect(parseUsbDuration(9223372036855), isNull);
    expect(formatUsbDuration(parseUsbDuration(155000)!), '02:35');
    expect(formatUsbDuration(parseUsbDuration(3723000)!), '1:02:03');
  });
}
