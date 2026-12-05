/// Tracks observed transfer bytes using a smoothed rate; verification time is
/// excluded by callers because it is not predictable from the copy rate.
class CopySpeed {
  int _lastBytes = 0;
  Duration _lastSample = Duration.zero;
  Duration _lastChange = Duration.zero;
  double? _rate;

  void update(int bytes, Duration elapsed) {
    if (bytes > _lastBytes) _lastChange = elapsed;
    final seconds = (elapsed - _lastSample).inMilliseconds / 1000;
    if (seconds < 0.5) return;
    final current = (bytes - _lastBytes) / seconds;
    if (current > 0) {
      _rate = _rate == null ? current : _rate! * 0.75 + current * 0.25;
    }
    _lastBytes = bytes;
    _lastSample = elapsed;
  }

  double? rate(Duration elapsed) =>
      elapsed.inSeconds < 2 ||
          elapsed - _lastChange > const Duration(seconds: 3)
      ? null
      : _rate;

  Duration? remaining(int remainingBytes, Duration elapsed) {
    final speed = rate(elapsed);
    if (speed == null || speed <= 0 || remainingBytes <= 0) return null;
    final seconds = (remainingBytes / speed).ceil();
    if (seconds > 86400 * 365) return null;
    return Duration(seconds: seconds);
  }
}
