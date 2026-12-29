import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/models/course.dart';
import 'package:schedule_extract_app/models/course_exception.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/course_expansion.dart';
import 'package:schedule_extract_app/services/ics_builder.dart';
import 'package:schedule_extract_app/services/weeks.dart';

void main() {
  final term = DateTime(2026, 3, 2);
  const periods = {
    1: ('08:20', '09:05'),
    2: ('09:10', '09:55'),
    3: ('10:05', '10:50'),
    4: ('10:55', '11:40'),
  };
  final course = Course(
    id: 8,
    title: '操作系统',
    weekday: 3,
    startPeriod: 1,
    endPeriod: 2,
    weeksSpec: parseWeeks('1-5单周'),
    location: '理科楼 201',
  );
  const move = CourseException(
      id: 1,
      courseId: 8,
      sourceWeek: 1,
      kind: CourseExceptionKind.move,
      targetWeek: 2,
      weekday: 5,
      startPeriod: 3,
      endPeriod: 4,
      location: '博学楼 302');
  const cancel = CourseException(
      id: 2, courseId: 8, sourceWeek: 3, kind: CourseExceptionKind.cancel);
  const makeup = CourseException(
      id: 3,
      courseId: 8,
      sourceWeek: 3,
      kind: CourseExceptionKind.makeup,
      targetWeek: 5,
      weekday: 3,
      startPeriod: 3,
      endPeriod: 4);

  List<Schedule> expand(List<CourseException> changes) =>
      expandCoursesForTerm([course], term, periods, exceptions: changes);

  test('单周课可调到双周，停课后可另加补课，删除变更完整还原', () {
    final changes = [move, cancel, makeup];
    final items = expand(changes);
    expect(items.map((s) => s.startTime), [
      DateTime(2026, 3, 13, 10, 5),
      DateTime(2026, 4, 1, 8, 20),
      DateTime(2026, 4, 1, 10, 5),
    ]);
    expect(items.map((s) => s.courseSourceWeek), [1, 5, 3]);
    expect(items.map((s) => s.location), ['博学楼 302', '理科楼 201', '理科楼 201']);
    expect(items.first.endTime, DateTime(2026, 3, 13, 11, 40));
    expect(
        expandCoursesOnDay([course], DateTime(2026, 4, 1), term, periods,
            exceptions: changes),
        hasLength(2));
    expect(expand([]).map((s) => s.startTime.day), [4, 18, 1]);
    expect(course.weeksSpec.weeks, [1, 3, 5]);
    expect(expandCoursesForTerm([course], null, periods, exceptions: changes),
        isEmpty);
  });

  test('调课与补课使用独立、稳定的提醒和 ICS 标识', () {
    final items = expand([move, makeup]);
    final notices = courseNotifications(items, now: term);
    expect(notices.map((s) => s.id).toSet(), hasLength(4));
    expect(notices.first.id, virtualNotificationId(8, 1));
    expect(notices.first.remindAt, DateTime(2026, 3, 13, 9, 50));
    expect(notices.last.courseException, makeup);
    expect(courseNotifications(items, now: term, horizonDays: 10), isEmpty);
    Set<String> uids(List<Schedule> list) => buildCalendar(list)
        .split('\r\n')
        .where((line) => line.startsWith('UID:'))
        .toSet();
    expect(uids(items), hasLength(4));
    expect(uids(items), containsAll(uids(expand([]))));
    final ics = buildCalendar(expand([move, cancel, makeup]));
    expect(ics, contains('DTSTART:20260313T100500'));
    expect(ics, isNot(contains('DTSTART:20260304')));
    expect(ics, isNot(contains('DTSTART:20260318')));
  });

  test('同一课程的其他周和补课也可能冲突，仅排除正在编辑的课次', () {
    List<Schedule> conflicts(CourseException draft, List<Schedule> items) =>
        courseConflicts(
            course: course,
            draft: draft,
            termStart: term,
            periodMap: periods,
            schedules: items);
    final items = expand([move, makeup]);
    expect(conflicts(move, items), isEmpty);
    expect(conflicts(makeup, items), isEmpty);
    expect(conflicts(cancel, items), isEmpty);
    final next = CourseException.fromJson(
        {...move.toJson(), 'weekday': 3, 'target_week': 5, 'start_period': 2});
    expect(conflicts(next, items), hasLength(2));
    final sameTime =
        CourseException.fromJson({...next.toJson(), 'id': 0, 'target_week': 1});
    expect(conflicts(sameTime, expand([])), isEmpty);
    final extra =
        CourseException.fromJson({...sameTime.toJson(), 'kind': 'makeup'});
    expect(conflicts(extra, expand([])), hasLength(1));
  });

  test('普通日程跨天重叠也提示，首尾相接不冲突', () {
    final target = expand([move]).first;
    final meeting = Schedule(
        id: 8,
        title: '会议',
        type: ScheduleType.task,
        startTime: DateTime(2026, 3, 12, 19),
        endTime: target.startTime);
    final overlap = meeting.copyWith(endTime: target.endTime);
    final conflicts = courseConflicts(
        course: course,
        draft: move,
        termStart: term,
        periodMap: periods,
        schedules: [
          meeting,
          overlap,
          meeting.copyWith(
              startTime: target.endTime, endTime: DateTime(2026, 3, 13, 12)),
        ]);
    expect(conflicts, [overlap]);
  });

  test('拒绝非法原周、越界目标和错误的停课数据', () {
    for (final fields in [
      {'source_week': 2},
      {'target_week': 31},
      {'end_period': 1},
      {'weekday': 8},
      {'kind': 'cancel'},
      {'course_id': 9},
    ]) {
      final draft = CourseException.fromJson({...move.toJson(), ...fields});
      expect(() => draft.validate(course), throwsFormatException);
    }
  });
}
