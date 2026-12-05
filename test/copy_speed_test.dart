import 'package:elio/core/usb/copy_speed.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('estimates from smoothed samples and hides a stalled rate', () {
    final speed = CopySpeed();
    speed.update(1000, const Duration(seconds: 1));
    expect(speed.rate(const Duration(seconds: 1)), isNull);
    speed.update(3000, const Duration(seconds: 2));
    expect(speed.rate(const Duration(seconds: 2)), closeTo(1250, 0.1));
    expect(
      speed.remaining(2500, const Duration(seconds: 2)),
      const Duration(seconds: 2),
    );
    expect(speed.rate(const Duration(seconds: 6)), isNull);
    expect(speed.remaining(2500, const Duration(seconds: 6)), isNull);
  });
}
