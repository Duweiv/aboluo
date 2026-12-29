import '../models/course.dart';
import '../models/course_exception.dart';
import '../models/schedule.dart';
import 'weeks.dart';

/// 课程虚拟日程保留负 id，点击时由原周次、调整记录区分同一门课的多个实例。
int virtualScheduleId(int courseId) => -courseId;

/// 偶数对应原始课次（含移动后的课次），奇数留给独立的补课记录。
int virtualNotificationId(int courseId, int weekNo) =>
    -2 * (courseId * (kMaxWeek + 1) + weekNo);

int _notificationId(Schedule occurrence) {
  final change = occurrence.courseException;
  if (change != null && change.kind == CourseExceptionKind.makeup) {
    return -(change.id * 2 + 1);
  }
  return virtualNotificationId(-occurrence.id, occurrence.courseSourceWeek!);
}

DateTime _mondayOf(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day - value.weekday + 1);

/// 用自然日计算学期周次，避免夏令时切换时少算一天。
int? weekNumberOf(DateTime day, DateTime? termStart) {
  if (termStart == null) return null;
  final diffDays = _mondayOf(day).difference(_mondayOf(termStart)).inDays;
  if (diffDays < 0) return null;
  final weekNo = diffDays ~/ 7 + 1;
  return weekNo <= kMaxWeek ? weekNo : null;
}

Schedule? _occurrence(
  Course course,
  int sourceWeek,
  DateTime termStart,
  Map<int, (String, String)> periodMap,
  CourseException? change,
) {
  if (change?.kind == CourseExceptionKind.cancel) return null;
  final start = periodMap[change?.startPeriod ?? course.startPeriod];
  final end = periodMap[change?.endPeriod ?? course.endPeriod];
  if (start == null || end == null) return null;
  final day = weekDate(termStart, change?.targetWeek ?? sourceWeek,
      change?.weekday ?? course.weekday);
  final startTime = combineDateTime(day, start.$1);
  final endTime = combineDateTime(day, end.$2);
  if (!endTime.isAfter(startTime)) return null;
  final notes = <String>[
    if (course.teacher?.isNotEmpty == true) '教师：${course.teacher}',
    if (change == null)
      '周次：${course.weeksSpec.label()}'
    else
      '第$sourceWeek周${change.kind.label}',
  ];
  return Schedule(
    id: virtualScheduleId(course.id),
    title: course.title,
    type: ScheduleType.course,
    startTime: startTime,
    endTime: endTime,
    location: change?.location ?? course.location,
    notes: notes.join('；'),
    remindEnabled: course.remindEnabled,
    remindMinutes: course.remindMinutes,
    extractedBy: 'course',
    sourceFilename: course.sourceFilename,
    courseSourceWeek: sourceWeek,
    courseException: change,
  );
}

/// 先按原课次替换或取消，再加入独立补课。目标周不必属于原开课周次。
List<Schedule> expandCoursesForTerm(
  List<Course> courses,
  DateTime? termStart,
  Map<int, (String, String)> periodMap, {
  List<CourseException> exceptions = const [],
}) {
  if (termStart == null || periodMap.isEmpty) return const [];
  final replacements = <(int, int), CourseException>{};
  final extras = <(int, int), List<CourseException>>{};
  for (final change in exceptions) {
    final key = (change.courseId, change.sourceWeek);
    if (change.kind == CourseExceptionKind.makeup) {
      (extras[key] ??= []).add(change);
    } else {
      replacements[key] = change;
    }
  }
  final out = <Schedule>[];
  for (final course in courses) {
    for (final week in course.weeksSpec.weeks) {
      final key = (course.id, week);
      void add(CourseException? change) {
        final occurrence =
            _occurrence(course, week, termStart, periodMap, change);
        if (occurrence != null) out.add(occurrence);
      }

      add(replacements[key]);
      extras[key]?.forEach(add);
    }
  }
  return out..sort((a, b) => a.startTime.compareTo(b.startTime));
}

List<Schedule> expandCoursesOnDay(
  List<Course> courses,
  DateTime day,
  DateTime? termStart,
  Map<int, (String, String)> periodMap, {
  List<CourseException> exceptions = const [],
}) =>
    expandCoursesForTerm(courses, termStart, periodMap, exceptions: exceptions)
        .where((item) =>
            item.startTime.year == day.year &&
            item.startTime.month == day.month &&
            item.startTime.day == day.day)
        .toList();

/// 每个提醒使用稳定的系统通知 id，调到同一周或另加补课时不会覆盖其他课次。
List<Schedule> courseNotifications(
  List<Schedule> occurrences, {
  int horizonDays = 200,
  DateTime? now,
}) {
  final anchor = now ?? DateTime.now();
  final today = DateTime(anchor.year, anchor.month, anchor.day);
  final until = DateTime(today.year, today.month, today.day + horizonDays + 1);
  return [
    for (final item in occurrences)
      if (!item.startTime.isBefore(today) && item.startTime.isBefore(until))
        item.copyWith(id: _notificationId(item)),
  ];
}

/// 时间区间按左闭右开判断。移动只排除被移动的课次，补课仍需和原课比较。
List<Schedule> courseConflicts({
  required Course course,
  required CourseException draft,
  required DateTime termStart,
  required Map<int, (String, String)> periodMap,
  required Iterable<Schedule> schedules,
}) {
  draft.validate(course);
  if (draft.kind == CourseExceptionKind.cancel) return const [];
  final target =
      _occurrence(course, draft.sourceWeek, termStart, periodMap, draft);
  if (target == null) {
    throw const FormatException('目标节次时间无效，请检查节次设置');
  }
  final conflicts = schedules.where((other) {
    final change = other.courseException;
    if (draft.id > 0 && change?.id == draft.id) return false;
    if (draft.kind == CourseExceptionKind.move &&
        other.id == virtualScheduleId(draft.courseId) &&
        other.courseSourceWeek == draft.sourceWeek &&
        change?.kind != CourseExceptionKind.makeup) {
      return false;
    }
    return other.startTime.isBefore(target.endTime) &&
        other.endTime.isAfter(target.startTime);
  }).toList();
  return conflicts..sort((a, b) => a.startTime.compareTo(b.startTime));
}
