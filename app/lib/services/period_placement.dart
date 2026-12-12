/// 节次网格的课程放置计算——WakeUp 式周课表的行模型。
///
/// 网格行固定为节次（第 1~N 节），课程块跨节次合并（如 3-4 节一块）。
/// 时间不齐节次的日程按「开始时刻所在节次为起点、结束时刻之前
/// 最后一个已开始的节次为终点」吸附，不做任何时刻改写。
library;

import '../models/schedule.dart';

/// 一门日程在节次网格里的位置：第 [startPeriod] ~ [endPeriod] 节。
class PlacedCourse {
  const PlacedCourse({
    required this.schedule,
    required this.startPeriod,
    required this.endPeriod,
  });

  final Schedule schedule;
  final int startPeriod;
  final int endPeriod;

  int get span => endPeriod - startPeriod + 1;
}

/// 把 `HH:MM` 时刻解析成当天分钟数；非法返回 null。
int? clockToMinutes(String clock) {
  final parts = clock.split(':');
  if (parts.isEmpty) return null;
  final hour = int.tryParse(parts[0].trim());
  final minute = parts.length > 1 ? int.tryParse(parts[1].trim()) ?? 0 : 0;
  if (hour == null || hour < 0 || hour > 23 || minute < 0 || minute > 59) {
    return null;
  }
  return hour * 60 + minute;
}

/// 把一门日程吸附到节次；[periodMap] 为「节次 → (开始, 结束)」。
///
/// * 起始节 = 开始时刻之前最后一个已开始的节次（更早则取第 1 节）；
/// * 结束节 = 结束时刻之前最后一个已开始的节次（不早于起始节）。
/// 节次表为空或时刻无法解析时返回 null。
PlacedCourse? placeCourse(Schedule schedule, Map<int, (String, String)> periodMap) {
  if (periodMap.isEmpty) return null;
  final startMinutes = clockToMinutes(
    '${schedule.startTime.hour}:${schedule.startTime.minute}',
  );
  final endMinutes = clockToMinutes(
    '${schedule.endTime.hour}:${schedule.endTime.minute}',
  );
  if (startMinutes == null || endMinutes == null) return null;

  final starts = <int, int>{
    for (final entry in periodMap.entries)
      entry.key: clockToMinutes(entry.value.$1) ?? -1,
  };
  final sortedPeriods = starts.keys.toList()..sort();

  // 起始节：最后一个 start <= 时刻 的节次；时刻早于所有节次时取第一节
  var startPeriod = sortedPeriods.first;
  for (final period in sortedPeriods) {
    if (starts[period]! <= startMinutes) startPeriod = period;
  }
  // 结束节：最后一个 start < 时刻 的节次；时刻早于所有节次开始时落到起始节
  var endPeriod = startPeriod;
  for (final period in sortedPeriods) {
    if (starts[period]! < endMinutes) endPeriod = period;
  }
  if (endPeriod < startPeriod) endPeriod = startPeriod;
  return PlacedCourse(
    schedule: schedule,
    startPeriod: startPeriod,
    endPeriod: endPeriod,
  );
}

/// 周网格总行数：以节次表覆盖的最大节次打底（默认作息 10 行），
/// 再被课程实际占用的最大节次撑高，限制在 10~14 行之间。
int rowCountFor(Map<int, (String, String)> periodMap, Iterable<PlacedCourse> placed) {
  var rows = periodMap.keys.isEmpty ? 10 : periodMap.keys.reduce(_max);
  for (final course in placed) {
    if (course.endPeriod > rows) rows = course.endPeriod;
  }
  if (rows < 10) rows = 10;
  if (rows > 14) rows = 14;
  return rows;
}

/// 按星期几分组放置一周日程；返回长度 7 的列表（下标 0 = 周一）。
List<List<PlacedCourse>> placeWeek(
  List<Schedule> schedules,
  Map<int, (String, String)> periodMap,
) {
  final days = List<List<PlacedCourse>>.generate(7, (_) => <PlacedCourse>[]);
  for (final schedule in schedules) {
    final placed = placeCourse(schedule, periodMap);
    if (placed == null) continue;
    days[schedule.startTime.weekday - 1].add(placed);
  }
  // 先按开始节升序、跨度降序排，后面的布局层按此顺序切列
  for (final day in days) {
    day.sort((a, b) {
      final byStart = a.startPeriod.compareTo(b.startPeriod);
      if (byStart != 0) return byStart;
      return b.span.compareTo(a.span);
    });
  }
  return days;
}

int _max(int a, int b) => a > b ? a : b;
