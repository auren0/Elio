/// Formatting helpers for byte sizes, throughput rates, and remaining time / durations.
class TransferFormatting {
  const TransferFormatting._();

  /// Formats byte quantities into human-readable B, KiB, MiB, GiB, or TiB.
  /// If [isRussian] is true, uses comma for decimals.
  static String formatBytes(num bytes, {bool isRussian = false}) {
    if (bytes < 0) return '0 B';
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final formatted = value.toStringAsFixed(unit == 0 ? 0 : 1);
    final localized = isRussian ? formatted.replaceAll('.', ',') : formatted;
    return '$localized ${units[unit]}';
  }

  /// Formats transfer rate (bytes per second) into e.g. "12.4 MiB/s".
  static String formatSpeed(double? bytesPerSecond, {bool isRussian = false}) {
    if (bytesPerSecond == null || bytesPerSecond <= 0) return '—';
    final formattedBytes = formatBytes(bytesPerSecond, isRussian: isRussian);
    final perSec = isRussian ? 'с' : 's';
    return '$formattedBytes/$perSec';
  }

  /// Formats remaining time (ETA) or returns localized status text.
  static String formatEta(Duration? eta, {bool isRussian = false}) {
    if (eta == null) {
      return isRussian ? 'Расчёт оставшегося времени…' : 'Calculating…';
    }
    if (eta.inSeconds < 60) {
      return isRussian ? 'Менее минуты' : 'Less than a minute remaining';
    }
    final minutes = eta.inMinutes;
    final seconds = eta.inSeconds % 60;
    if (isRussian) {
      return '$minutes мин $seconds сек';
    }
    return '$minutes min $seconds sec';
  }

  /// Formats an elapsed duration into MM:SS or HH:MM:SS.
  static String formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes % 60;
    final seconds = duration.inSeconds % 60;
    final twoDigitsMin = minutes.toString().padLeft(2, '0');
    final twoDigitsSec = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$twoDigitsMin:$twoDigitsSec';
    }
    return '$twoDigitsMin:$twoDigitsSec';
  }
}
