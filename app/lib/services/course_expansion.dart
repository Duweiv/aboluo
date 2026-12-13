/// 课程的虚拟展开——课程实体 → 具体某天的 [Schedule] 视图。
///
/// 课程本身只存「星期 + 节次 + 周次」，月历与提醒看到的"每节课"
/// 由这里按需生成，不落库。
///
/// **id 约定**：虚拟日程的 id 一律为负数，与真实日程（正数 id）区分：
/// * 展示/点击用：`virtualScheduleId` = -courseId；
/// * 通知排期用：`virtualNotificationId` = -(courseId * 1000 + weekNo)，
///   保证同一门课每周的提醒互不覆盖（int32 内）。
library;

import '../models/course.dart';
import '../models/schedule.dart';
import 'weeks.dart';

/// 课程实例对应的"日程" id（负数）
int virtualScheduleId(int courseId) => -courseId;

/// 课程实例用于系统通知的 id（负数且每周唯一）
int virtualNotificationId(int courseId, int weekNo) => -(courseId * 1000 + weekNo);

DateTime _mondayOf(DateTime value) {
  final date = DateTime(value.year, value.month, value.day);
  return date.subtract(Duration(days: date.weekday - 1));
}

/// day 所处的学期周号（1..kMaxWeek）；未配置学期起点或越界时返回 null。
int? weekNumberOf(DateTime day, DateTime? termStart) {
  if (termStart == null) return null;
  final diffDays = _mondayOf(day).difference(_mondayOf(termStart)).inDays;
  if (diffDays < 0 || diffDays % 7 != 0) return null;
  final weekNo = diffDays ~/ 7 + 1;
  return (weekNo >= 1 && weekNo <= kMaxWeek) ? weekNo : null;
}

/// 课程在 [day]（自然日）的上课实例；当天不上课返回 null。
///
/// 起止时刻由节次对照表推导；节次缺配置时返回 null（不猜测）。
Schedule? courseOccurrenceOn(
  Course course,
  DateTime day,
  DateTime? termStart,
  Map<int, (String, String)> periodMap,
) {
  if (day.weekday != course.weekday) return null;
  final weekNo = weekNumberOf(day, termStart);
  if (weekNo == null || !course.weeksSpec.weeks.contains(weekNo)) return null;
  final startEntry = periodMap[course.startPeriod];
  final endEntry = periodMap[course.endPeriod];
  if (startEntry == null || endEntry == null) return null;

  final notes = <String>[
    if (course.teacher != null && course.teacher!.isNotEmpty) '教师：${course.teacher}',
    '周次：${course.weeksSpec.label()}',
  ];
  return Schedule(
    id: virtualScheduleId(course.id),
    title: course.title,
    type: ScheduleType.course,
    startTime: combineDateTime(day, startEntry.$1),
    endTime: combineDateTime(day, endEntry.$2),
    location: course.location,
    notes: notes.isEmpty ? null : notes.join('；'),
    remindEnabled: course.remindEnabled,
    remindMinutes: course.remindMinutes,
    extractedBy: 'course',
    sourceFilename: course.sourceFilename,
  );
}

/// 一天里所有课程的上课实例（月历当日列表用）。
List<Schedule> expandCoursesOnDay(
  List<Course> courses,
  DateTime day,
  DateTime? termStart,
  Map<int, (String, String)> periodMap,
) {
  final out = <Schedule>[];
  for (final course in courses) {
    final occurrence = courseOccurrenceOn(course, day, termStart, periodMap);
    if (occurrence != null) out.add(occurrence);
  }
  return out;
}

/// 整个学期（第 1 ~ kMaxWeek 周）的全部上课实例（月历按日分组用）。
List<Schedule> expandCoursesForTerm(
  List<Course> courses,
  DateTime? termStart,
  Map<int, (String, String)> periodMap,
) {
  final out = <Schedule>[];
  for (final course in courses) {
    for (final week in course.weeksSpec.weeks) {
      if (termStart == null) break;
      final day = weekDate(termStart, week, course.weekday);
      final occurrence = courseOccurrenceOn(course, day, termStart, periodMap);
      if (occurrence != null) out.add(occurrence);
    }
  }
  return out;
}

/// 展开未来（含今天）[horizonDays] 天内的所有上课实例，供提醒排期。
///
/// 每条实例的 id 用 [virtualNotificationId]（课程 × 周唯一），
/// 避免 `NotificationService` 同 id 互相覆盖。
List<Schedule> expandCoursesForNotifications(
  List<Course> courses,
  DateTime? termStart,
  Map<int, (String, String)> periodMap, {
  int horizonDays = 200,
}) {
  if (courses.isEmpty) return const [];
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final end = today.add(Duration(days: horizonDays));
  final out = <Schedule>[];
  for (var day = today; !day.isAfter(end); day = day.add(const Duration(days: 1))) {
    final weekNo = weekNumberOf(day, termStart);
    if (weekNo == null) continue;
    for (final course in courses) {
      if (day.weekday != course.weekday) continue;
      if (!course.weeksSpec.weeks.contains(weekNo)) continue;
      final occurrence = courseOccurrenceOn(course, day, termStart, periodMap);
      if (occurrence == null) continue;
      out.add(occurrence.copyWith(id: virtualNotificationId(course.id, weekNo)));
    }
  }
  return out;
}
