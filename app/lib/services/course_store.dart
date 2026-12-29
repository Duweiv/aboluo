/// 课程与单次变更分别入库，月历和提醒在读取后按实际周次展开。
library;

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/course.dart';
import '../models/course_exception.dart';
import '../models/schedule.dart';
import 'app_database.dart';
import 'course_expansion.dart' show weekNumberOf;
import 'local_schedule_store.dart';
import 'local_settings_store.dart';
import 'period_placement.dart';
import 'weeks.dart';

/// 由周号集合构造 [WeekSpec]：自动识别连续区间与单双周，便于 label() 紧凑展示。
WeekSpec weekSpecFromWeeks(Set<int> weekSet) {
  final weeks = weekSet.where((week) => week >= 1 && week <= kMaxWeek).toList()
    ..sort();
  if (weeks.isEmpty) return const WeekSpec();
  String parity = 'all';
  if (weeks.length > 1) {
    // 等差 2 数列视作单/双周，连续区间为每周，其余保持"每周"（label 会逐个列出）
    final isStepTwo = weeks
        .asMap()
        .entries
        .every((entry) => entry.value == weeks.first + 2 * entry.key);
    if (isStepTwo) {
      parity = weeks.first.isOdd ? 'odd' : 'even';
    }
  }
  return WeekSpec(
    weeks: weeks,
    start: weeks.first,
    end: weeks.last,
    parity: parity,
    text: '',
  );
}

String _clockOf(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

class CourseStore {
  /// 保留旧接口的 forceReload 参数，避免不同页面的本地副本过期。
  Future<List<Course>> getAll({bool forceReload = false}) async {
    final db = await AppDatabase.instance;
    final rows = await db.query('courses', orderBy: 'id');
    return List.unmodifiable(rows.map(AppDatabase.readCourse));
  }

  Future<Course> create(Course draft) async {
    draft = _validated(draft);
    final db = await AppDatabase.instance;
    final now = DateTime.now();
    final item = draft.copyWith(createdAt: now, updatedAt: now);
    final id =
        await db.insert('courses', AppDatabase.courseRow(item)..remove('id'));
    return item.copyWith(id: id);
  }

  Future<Course> update(Course updated) async {
    updated = _validated(updated);
    final db = await AppDatabase.instance;
    return db.transaction((txn) async {
      final adjustments = await txn.query('course_exceptions',
          columns: ['source_week'],
          where: 'course_id = ?',
          whereArgs: [updated.id]);
      for (final adjustment in adjustments) {
        final week = adjustment['source_week'];
        if (!updated.weeksSpec.weeks.contains(week)) {
          throw FormatException('第 $week 周已有单次调整，请先撤销该周的调整再修改周次。');
        }
      }
      final item = updated.copyWith(updatedAt: DateTime.now());
      final count = await txn.update(
          'courses', AppDatabase.courseRow(item)..remove('id'),
          where: 'id = ?', whereArgs: [item.id]);
      if (count == 0) throw StateError('课程不存在或已被删除');
      return item;
    });
  }

  Future<void> delete(int id) async {
    final db = await AppDatabase.instance;
    await db.delete('courses', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<CourseException>> getExceptions() async {
    final db = await AppDatabase.instance;
    final rows = await db.query('course_exceptions', orderBy: 'id');
    return List.unmodifiable(rows.map(CourseException.fromJson));
  }

  /// 校验和写入共用事务。不能因编辑已撤销的调整而重新创建它。
  Future<CourseException> saveException(CourseException change) async {
    final db = await AppDatabase.instance;
    try {
      return await db.transaction((txn) async {
        final rows = await txn
            .query('courses', where: 'id = ?', whereArgs: [change.courseId]);
        if (rows.isEmpty) throw const FormatException('课程不存在或已被删除');
        change.validate(AppDatabase.readCourse(rows.single));
        final row = change.toJson()..remove('id');
        if (change.id == 0) {
          final id = await txn.insert('course_exceptions', row);
          return CourseException.fromJson({...row, 'id': id});
        }
        final count = await txn.update('course_exceptions', row,
            where: 'id = ? AND course_id = ?',
            whereArgs: [change.id, change.courseId]);
        if (count == 0) throw const FormatException('这次调整不存在或已撤销');
        return change;
      });
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError()) {
        throw const FormatException('这节课已有调课或停课记录，请先编辑或撤销原调整。');
      }
      rethrow;
    }
  }

  Future<void> deleteException(int id) async {
    final db = await AppDatabase.instance;
    await db.delete('course_exceptions', where: 'id = ?', whereArgs: [id]);
  }

  Course _validated(Course course) {
    final errors = <String>[];
    if (course.title.trim().isEmpty) errors.add('课程名不能为空');
    if (course.weekday < 1 || course.weekday > 7) errors.add('星期取值非法');
    if (course.startPeriod < 1 || course.endPeriod < course.startPeriod) {
      errors.add('节次区间不合法');
    }
    final weeks = course.weeksSpec.weeks;
    if (weeks.isEmpty || weeks.any((week) => week < 1 || week > kMaxWeek)) {
      errors.add('周次信息无法解析');
    }
    if (errors.isNotEmpty) throw FormatException(errors.join('\n'));
    // copyWith 仅传入新周次时，不能让旧周次文本在下次读取时覆盖新安排。
    if (course.weeksText.isNotEmpty &&
        !listEquals(parseWeeks(course.weeksText).weeks, weeks)) {
      return course.copyWith(weeksText: course.weeksSpec.label());
    }
    return course;
  }

  /// 课表行导入为课程——取代原 `importTimetableRows` 的展开导入。
  ///
  /// 每行要求：标题、星期、周次、起止时间（节次反推）；地点不是硬性条件，
  /// 没有地点的课程照常导入（存 null，显示"地点待确认"）。
  /// 缺标题/星期/周次/时间的行被跳过并给出原因。
  /// 幂等去重键：`title|weekday|startPeriod|location`（周次变更请走编辑）。
  Future<ImportOutcome> importCourses(
    List<TimetableRowInput> rows, {
    required Map<int, (String, String)> periodMap,
    String? sourceFilename,
  }) async {
    final db = await AppDatabase.instance;
    return db.transaction((txn) async {
      final outcome = ImportOutcome();
      final stored = await txn.query(
        'courses',
        columns: ['title', 'weekday', 'start_period', 'location'],
      );
      final existing = {
        for (final row in stored)
          (
            row['title'],
            row['weekday'],
            row['start_period'],
            row['location'] ?? ''
          ),
      };
      final batch = txn.batch();
      final now = DateTime.now();
      for (final row in rows) {
        final title = row.title.trim();
        if (title.isEmpty) {
          outcome.addSkip('（无标题）', '课程名为空');
          continue;
        }
        if (row.startTime == null || row.endTime == null) {
          outcome.addSkip(title, '开始/结束时间待确认：请先在学期设置里填节次时间对照');
          continue;
        }
        final weekday = row.weekday;
        if (weekday == null || weekday < 1 || weekday > 7) {
          outcome.addSkip(title, '星期待确认：原文没有标出星期几');
          continue;
        }
        // 地点不是导入的硬性条件：没写地点/标了"未排地点"也照常导入（存 null，显示"地点待确认"）
        final rawLocation = (row.location ?? '').trim();
        final location =
            rawLocation.isEmpty || kUnplacedLocations.contains(rawLocation)
                ? null
                : rawLocation;
        final spec = row.weeksSpec;
        if (spec == null || spec.isEmpty) {
          outcome.addSkip(
              title,
              row.weeksText == null || row.weeksText!.isEmpty
                  ? '周次待确认：原文没有解析出周次'
                  : '周次信息缺失或无法解析');
          continue;
        }

        // 时刻 → 节次区间：复用 placeCourse 的吸附规则（解析出的时刻本就来自节次表）
        final day = DateTime(2000, 1, 3); // 任取一个周一，仅用于合成占位时间
        final placed = placeCourse(
          Schedule(
            id: 0,
            title: title,
            type: ScheduleType.course,
            startTime: combineDateTime(day, row.startTime!),
            endTime: combineDateTime(day, row.endTime!),
          ),
          periodMap,
        );
        if (placed == null) {
          outcome.addSkip(title, '节次时间对照为空，无法定位节次区间');
          continue;
        }

        final key = (title, weekday, placed.startPeriod, location ?? '');
        outcome.occurrences += 1;
        if (!existing.add(key)) {
          outcome.duplicates += 1;
          continue;
        }

        final item = Course(
          id: 0,
          title: title,
          weekday: weekday,
          startPeriod: placed.startPeriod,
          endPeriod: placed.endPeriod,
          weeksSpec: spec,
          weeksText: spec.label(),
          location: location,
          teacher:
              (row.teacher ?? '').trim().isEmpty ? null : row.teacher!.trim(),
          sourceFilename: sourceFilename,
          createdAt: now,
          updatedAt: now,
        );
        batch.insert('courses', AppDatabase.courseRow(item)..remove('id'));
        outcome.created += 1;
      }

      if (outcome.created > 0) await batch.commit(noResult: true);
      return outcome;
    });
  }

  /// 未设置学期起点时保留旧版按周导入的散日程，之后可重试。
  /// 课程写入、散日程删除与完成标记在同一事务中，避免中途退出造成重复。
  Future<void> migrateFromSchedules(LocalScheduleStore scheduleStore) async {
    final db = await AppDatabase.instance;
    final termStart = await LocalSettingsStore.loadTermStart();
    if (termStart == null) return;
    final periodMap = await LocalSettingsStore.resolvePeriodMap();
    await db.transaction((txn) async {
      final completed = await txn.query('migrations',
          where: 'name = ?', whereArgs: [AppDatabase.legacyGrouping]);
      if (completed.isNotEmpty) return;
      final rows = await txn.query('schedules',
          where: 'extracted_by = ? AND type = ?',
          whereArgs: ['timetable', ScheduleType.course.value],
          orderBy: 'id');
      final imported = rows.map(AppDatabase.readSchedule);
      final batch = txn.batch();

      // 分组：同一门课的散日程共享 标题|星期|起止时刻|地点
      final groups = <(String, int, String, String, String), List<Schedule>>{};
      for (final item in imported) {
        final key = (
          item.title,
          item.startTime.weekday,
          _clockOf(item.startTime),
          _clockOf(item.endTime),
          item.location ?? ''
        );
        groups.putIfAbsent(key, () => []).add(item);
      }

      final now = DateTime.now();

      for (final items in groups.values) {
        final first = items.first;

        // 周号反算：日期所在周相对学期第 1 周
        final weekSet = <int>{};
        var valid = true;
        for (final item in items) {
          final weekNo = weekNumberOf(item.startTime, termStart);
          if (weekNo == null) {
            valid = false;
            break;
          }
          weekSet.add(weekNo);
        }
        if (!valid || weekSet.isEmpty) continue;

        // 节次反推：先精确匹配节次表，匹配不到再吸附
        var startPeriod = -1;
        var endPeriod = -1;
        for (final mapEntry in periodMap.entries) {
          if (mapEntry.value.$1 == _clockOf(first.startTime)) {
            startPeriod = mapEntry.key;
          }
          if (mapEntry.value.$2 == _clockOf(first.endTime)) {
            endPeriod = mapEntry.key;
          }
        }
        if (startPeriod < 0 || endPeriod < 0) {
          final placed = placeCourse(first, periodMap);
          if (placed == null) continue;
          startPeriod = placed.startPeriod;
          endPeriod = placed.endPeriod;
        }

        // 教师从备注「教师：xxx」里恢复
        final teacherMatch =
            RegExp(r'教师：([^；;]+)').firstMatch(first.notes ?? '');

        final spec = weekSpecFromWeeks(weekSet);
        final course = Course(
          id: 0,
          title: first.title,
          weekday: first.startTime.weekday,
          startPeriod: startPeriod,
          endPeriod: endPeriod,
          weeksSpec: spec,
          weeksText: spec.label(),
          location: first.location,
          teacher: teacherMatch?.group(1)?.trim(),
          remindEnabled: first.remindEnabled,
          remindMinutes: first.remindMinutes,
          sourceFilename: first.sourceFilename,
          createdAt: now,
          updatedAt: now,
        );
        batch.insert('courses', AppDatabase.courseRow(course)..remove('id'));
        for (final item in items) {
          batch.delete('schedules', where: 'id = ?', whereArgs: [item.id]);
        }
      }

      batch.insert('migrations', {'name': AppDatabase.legacyGrouping});
      await batch.commit(noResult: true);
    });
  }
}
