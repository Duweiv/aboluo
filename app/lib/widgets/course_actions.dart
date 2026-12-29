import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/course_exception.dart';
import '../services/weeks.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

enum CourseAction { adjust, addMakeup, undo, editSeries }

String _slot(Course course, int week, DateTime? termStart,
    [CourseException? change]) {
  final targetWeek = change?.targetWeek ?? week;
  final day = change?.weekday ?? course.weekday;
  final start = change?.startPeriod ?? course.startPeriod;
  final end = change?.endPeriod ?? course.endPeriod;
  final date = termStart == null ? null : weekDate(termStart, targetWeek, day);
  final weekday = '周${'一二三四五六日'[day - 1]}';
  final when = date == null ? weekday : '${Formatters.monthDay(date)} $weekday';
  final periods = start == end ? '第$start节' : '第$start–$end节';
  final room = change?.location ?? course.location;
  return [
    '第$targetWeek周',
    when,
    periods,
    if (room != null && room.isNotEmpty) room,
  ].join(' · ');
}

String _details(
    Course course, int week, DateTime? termStart, CourseException? change) {
  final original = _slot(course, week, termStart);
  if (change == null) return original;
  if (change.kind == CourseExceptionKind.cancel) return '已停课  $original';
  final target = _slot(course, week, termStart, change);
  return '原课  $original\n${change.kind.label}  $target';
}

Future<T?> _showSheet<T>(
    BuildContext context, String title, List<Widget> items) {
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: Colors.white,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 14),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Text(title,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                )),
          ),
          ...items,
        ],
      ),
    ),
  );
}

/// 周课表、月历和调整记录共用同一个操作入口。
Future<CourseAction?> showCourseActions(
  BuildContext context, {
  required Course course,
  required int sourceWeek,
  required DateTime? termStart,
  CourseException? change,
}) {
  Widget action(CourseAction action, IconData icon, String label,
          {String? hint, bool enabled = true}) =>
      ListTile(
        leading:
            Icon(icon, color: enabled ? AppTheme.primary : AppTheme.textMuted),
        title: Text(label),
        subtitle: hint == null ? null : Text(hint),
        enabled: enabled,
        onTap: enabled ? () => Navigator.pop(context, action) : null,
      );

  return _showSheet<CourseAction>(context, course.title, [
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: Text(_details(course, sourceWeek, termStart, change),
          style: const TextStyle(
              fontSize: 13, height: 1.65, color: AppTheme.textMuted)),
    ),
    const Divider(),
    action(CourseAction.adjust, Icons.event_repeat_rounded,
        change == null ? '调整本次课程' : '修改本次${change.kind.label}',
        hint: termStart == null
            ? '请先在设置中选择开学日期'
            : change == null
                ? '调课、停课或补课'
                : null,
        enabled: termStart != null),
    if (change != null) ...[
      if (change.kind != CourseExceptionKind.makeup && termStart != null)
        action(CourseAction.addMakeup, Icons.more_time_rounded, '另加一次补课'),
      action(CourseAction.undo, Icons.undo_rounded, '撤销${change.kind.label}'),
    ],
    action(CourseAction.editSeries, Icons.edit_calendar_outlined, '编辑整门课',
        hint: course.weeksSpec.label()),
  ]);
}

/// 停课或调出原周后，仍可从这里找到记录并修改或撤销。
Future<CourseException?> showCourseHistory(
  BuildContext context, {
  required List<Course> courses,
  required List<CourseException> changes,
  required DateTime? termStart,
}) {
  final byId = {for (final course in courses) course.id: course};
  return _showSheet<CourseException>(context, '课程调整记录', [
    if (changes.isEmpty)
      const Padding(
        padding: EdgeInsets.all(16),
        child: Text('还没有调整记录。点按课表中的课程，选择「调整本次课程」即可开始。'),
      ),
    for (final change in changes)
      if (byId[change.courseId] case final course?)
        ListTile(
          title: Text('${course.title} · ${change.kind.label}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(_details(course, change.sourceWeek, termStart, change),
              style: const TextStyle(fontSize: 13, height: 1.6)),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.pop(context, change),
        ),
  ]);
}
