import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/models/course.dart';
import 'package:schedule_extract_app/models/course_exception.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/app_database.dart';
import 'package:schedule_extract_app/services/course_store.dart';
import 'package:schedule_extract_app/services/local_schedule_store.dart';
import 'package:schedule_extract_app/services/local_settings_store.dart';
import 'package:schedule_extract_app/services/weeks.dart';

Future<String> _useFileDatabase() async {
  final directory = await Directory.systemTemp.createTemp('aboluo-test-');
  final file = File('${directory.path}/test.db');
  await AppDatabase.resetForTest(path: file.path);
  addTearDown(() async {
    await AppDatabase.resetForTest();
    if (await file.exists()) await file.delete();
    await directory.delete();
  });
  return file.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final courses = CourseStore();
  final schedules = LocalScheduleStore();
  final term = DateTime(2026, 12, 7);
  final course = Course(
    id: 7,
    title: '操作系统',
    weekday: 3,
    startPeriod: 1,
    endPeriod: 2,
    weeksSpec: parseWeeks('1-15单周'),
    weeksText: '1-15单周',
    location: '理科楼 201',
    teacher: '林老师',
    remindEnabled: false,
    remindMinutes: 30,
    sourceFilename: '课表.pdf',
    createdAt: term,
    updatedAt: term,
  );
  final schedule = Schedule(
    id: 5,
    title: '读书会',
    type: ScheduleType.activity,
    startTime: DateTime(2026, 12, 7, 10, 5),
    endTime: DateTime(2026, 12, 7, 11, 40),
    location: '图书馆',
    notes: '带学生证',
    remindEnabled: false,
    remindMinutes: 60,
    extractedBy: 'heuristic',
    sourceFilename: '通知.docx',
    sourceSnippet: '周一上午读书会',
    createdAt: term,
    updatedAt: term,
  );
  final oldCourses = jsonEncode([course.toJson()]);
  final oldSchedules = jsonEncode([schedule.toCacheJson()]);

  setUp(() async {
    await AppDatabase.resetForTest();
    SharedPreferences.setMockInitialValues({});
  });
  tearDownAll(AppDatabase.resetForTest);

  test('同时首次读取完整迁移两张表，重启后不重复导入已删除的数据', () async {
    final path = await _useFileDatabase();
    SharedPreferences.setMockInitialValues({
      'store.courses': oldCourses,
      'store.schedules': oldSchedules,
      'store.course_next_id': 18,
      'store.next_id': 39,
    });
    final courseRead = courses.getAll();
    final scheduleRead = schedules.getAll();
    expect((await courseRead).single.toJson(), course.toJson());
    expect((await scheduleRead).single.toCacheJson(), schedule.toCacheJson());
    await schedules.delete(schedule.id);
    await courses.delete(course.id);
    await AppDatabase.resetForTest(path: path);
    expect(await schedules.getAll(), isEmpty);
    expect(await courses.getAll(), isEmpty);
    expect((await courses.create(course)).id, 18);
    expect((await schedules.create(schedule)).id, 39);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('store.courses'), oldCourses);
    expect(prefs.getString('store.schedules'), oldSchedules);
  });

  test('旧日程损坏时整库回滚，修复后可重试，未读入之前失败的课程', () async {
    await _useFileDatabase();
    SharedPreferences.setMockInitialValues({
      'store.courses': oldCourses,
      'store.schedules': '[{"id": 1},',
    });
    await expectLater(courses.getAll(), throwsFormatException);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('store.courses'), oldCourses);
    expect(prefs.getString('store.schedules'), '[{"id": 1},');
    await prefs.setString('store.courses', '[]');
    await prefs.setString('store.schedules', oldSchedules);
    expect(await courses.getAll(), isEmpty);
    expect((await schedules.getAll()).single.id, schedule.id);
  });

  test('拒绝旧库重复 ID，空表也保留自增序列，落后于现有 ID 的计数器不覆盖旧数据', () async {
    SharedPreferences.setMockInitialValues({
      'store.courses': jsonEncode([course.toJson(), course.toJson()]),
      'store.course_next_id': 3,
      'store.next_id': 42,
    });
    await expectLater(courses.getAll(), throwsFormatException);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('store.courses', oldCourses);
    expect((await courses.create(course)).id, course.id + 1);
    expect((await schedules.create(schedule)).id, 42);
  });

  test('旧版按周散日程等配置学期才合并，重复运行仅转换一次', () async {
    final original = schedule.copyWith(
      id: 1,
      type: ScheduleType.course,
      extractedBy: 'timetable',
      notes: '教师：李老师；备注',
    );
    final next = original.copyWith(
      id: 2,
      startTime: original.startTime.add(const Duration(days: 14)),
      endTime: original.endTime.add(const Duration(days: 14)),
    );
    SharedPreferences.setMockInitialValues({
      'store.schedules': jsonEncode([
        original.toCacheJson(),
        next.toCacheJson(),
        schedule.toCacheJson(),
      ]),
    });
    await courses.migrateFromSchedules(schedules);
    expect(await schedules.getAll(), hasLength(3));
    expect(await courses.getAll(), isEmpty);
    await LocalSettingsStore.saveTermStart(term);
    await Future.wait([
      courses.migrateFromSchedules(schedules),
      CourseStore().migrateFromSchedules(schedules),
    ]);
    final merged = (await courses.getAll()).single;
    expect(merged.weeksSpec.weeks, [1, 3]);
    expect(merged.teacher, '李老师');
    expect(merged.startPeriod, 3);
    expect(merged.endPeriod, 4);
    expect((await schedules.getAll()).single.id, schedule.id);
    await schedules.create(original);
    await courses.migrateFromSchedules(schedules);
    expect(await schedules.getAll(), hasLength(2));
    expect(await courses.getAll(), hasLength(1));
  });

  test('只改开课周次时旧文本不会覆盖新周次，无法为已移除的周次调课', () async {
    final created = await courses.create(course);
    await courses.update(created.copyWith(weeksSpec: parseWeeks('1周')));
    expect((await courses.getAll()).single.weeksSpec.weeks, [1]);
    await expectLater(
      courses.saveException(CourseException(
        courseId: created.id,
        sourceWeek: 3,
        kind: CourseExceptionKind.cancel,
      )),
      throwsFormatException,
    );
  });

  test('调停课互斥，补课可以多次，原课保持不变，撤销单次或级联删除', () async {
    final path = await _useFileDatabase();
    final created = await courses.create(course);
    final move = CourseException(
      courseId: created.id,
      sourceWeek: 3,
      kind: CourseExceptionKind.move,
      targetWeek: 4,
      weekday: 5,
      startPeriod: 3,
      endPeriod: 4,
      location: '博学楼 302',
    );
    final saved = await courses.saveException(move);
    expect(saved.id, greaterThan(0));
    await AppDatabase.resetForTest(path: path);
    expect((await courses.getExceptions()).single.toJson(), saved.toJson());
    CourseException cancel({int id = 0, int week = 3}) => CourseException(
          id: id,
          courseId: created.id,
          sourceWeek: week,
          kind: CourseExceptionKind.cancel,
        );
    await expectLater(courses.saveException(cancel()), throwsFormatException);
    await expectLater(
        courses.saveException(cancel(week: 2)), throwsFormatException);
    final updated = await courses.saveException(cancel(id: saved.id));
    expect((await courses.getExceptions()).single.toJson(), updated.toJson());
    for (final weekday in [5, 6]) {
      await courses.saveException(CourseException(
        courseId: created.id,
        sourceWeek: 3,
        kind: CourseExceptionKind.makeup,
        targetWeek: 4,
        weekday: weekday,
        startPeriod: 1,
        endPeriod: 2,
      ));
    }
    expect(await courses.getExceptions(), hasLength(3));
    await expectLater(
      courses.update(
          created.copyWith(weeksText: '1周', weeksSpec: parseWeeks('1周'))),
      throwsFormatException,
    );
    expect((await courses.getAll()).single.toJson(), created.toJson());
    await courses.deleteException(saved.id);
    expect(await courses.getExceptions(), hasLength(2));
    await expectLater(courses.saveException(updated), throwsFormatException);
    await courses.delete(created.id);
    expect(await courses.getExceptions(), isEmpty);
    await expectLater(courses.saveException(move), throwsFormatException);
  });

  test('并发新建日程不会覆盖，跨页面读取最新状态，大批量删除按实际数量返回', () async {
    final second = LocalScheduleStore();
    final created = await Future.wait([
      schedules.create(schedule),
      second.create(schedule.copyWith(title: '晚自习')),
    ]);
    expect(created.map((item) => item.id).toSet(), {1, 2});
    expect(await schedules.getAll(), hasLength(2));
    final ids = List.generate(1050, (i) => i + 3)..addAll([2, 2]);
    expect(await second.bulkDelete(ids), 1);
    expect((await schedules.getAll()).single.id, 1);
  });
}
