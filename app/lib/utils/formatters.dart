/// 统一的时间展示格式，避免各页面各自拼字符串。
class Formatters {
  Formatters._();

  static const List<String> _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  static String two(int value) => value.toString().padLeft(2, '0');

  /// 14:00
  static String time(DateTime value) => '${two(value.hour)}:${two(value.minute)}';

  /// 12月6日
  static String monthDay(DateTime value) => '${value.month}月${value.day}日';

  /// 2026年12月6日
  static String fullDate(DateTime value) => '${value.year}年${value.month}月${value.day}日';

  /// 2026年12月6日 周日
  static String fullDateWithWeek(DateTime value) =>
      '${fullDate(value)} ${weekday(value)}';

  static String weekday(DateTime value) => _weekdays[(value.weekday - 1) % 7];

  /// 14:00 - 15:40
  static String timeRange(DateTime start, DateTime end) =>
      '${time(start)} - ${time(end)}';

  /// 今天 / 明天 / 昨天 / 12月8日 周二
  static String relativeDay(DateTime value) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(value.year, value.month, value.day);
    final diff = target.difference(today).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '明天';
    if (diff == 2) return '后天';
    if (diff == -1) return '昨天';
    return '${monthDay(value)} ${weekday(value)}';
  }

  /// 2026-12-07（用于接口参数）
  static String isoDate(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${two(value.month)}-${two(value.day)}';

  /// 2026-12-07T00:00:00（用于接口参数，本地时间无时区）
  static String isoDateTime(DateTime value) => '${isoDate(value)}T${two(value.hour)}:${two(value.minute)}:${two(value.second)}';

  /// 提前 15 分钟 / 提前 1 天
  static String leadTime(int minutes) {
    if (minutes < 60) return '提前 $minutes 分钟';
    if (minutes % 1440 == 0) return '提前 ${minutes ~/ 1440} 天';
    if (minutes % 60 == 0) return '提前 ${minutes ~/ 60} 小时';
    return '提前 $minutes 分钟';
  }

  /// 刚刚 / 5 分钟前 / 3 小时前 / 2026-12-01 10:00
  static String updatedAt(DateTime? value) {
    if (value == null) return '从未同步';
    final diff = DateTime.now().difference(value);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    return '${isoDate(value)} ${time(value)}';
  }
}