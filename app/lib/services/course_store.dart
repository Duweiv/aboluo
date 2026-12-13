/// 本地课程存储——课表实体（一门课一份，不按周展开）。
///
/// 与 [LocalScheduleStore] 平行：日程存具体某天的安排，课程存
/// 「星期 + 节次 + 周次」的结构；展示与提醒时由 `course_expansion.dart`
/// 按学期起点虚拟展开。数据以 JSON 形式持久化在 SharedPreferences 中。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/course.dart';
import '../models/schedule.dart';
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

DateTime _mondayOf(DateTime value) {
  final date = DateTime(value.year, value.month, value.day);
  return date.subtract(Duration(days: date.weekday - 1));
}

String _clockOf(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

class CourseStore {
  static const String _kCourses = 'store.courses';
  static const String _kNextId = 'store.course_next_id';
  static const String _kMigrated = 'store.courses_migrated_v1';

  List<Course>? _cache;

  Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

  Future<List<Course>> getAll({bool forceReload = false}) async {
    if (!forceReload && _cache != null) return List.unmodifiable(_cache!);
    final prefs = await _prefs();
    final raw = prefs.getString(_kCourses);
    List<Course> items = const [];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          items = decoded
              .whereType<Map<String, dynamic>>()
              .map(Course.fromJson)
              .toList();
        }
      } on FormatException {
        items = const [];
      }
    }
    _cache = items;
    return List.unmodifiable(items);
  }

  Future<void> _saveAll(List<Course> items) async {
    _cache = items;
    final prefs = await _prefs();
    await prefs.setString(_kCourses, jsonEncode(items.map((item) => item.toJson()).toList()));
  }

  Future<int> _nextId() async {
    final prefs = await _prefs();
    final id = prefs.getInt(_kNextId) ?? 1;
    await prefs.setInt(_kNextId, id + 1);
    return id;
  }

  /// 校验并新建课程（表单保存）。周次无法解析时抛 [FormatException]。
  Future<Course> create(Course draft) async {
    _ensureValid(draft);
    final now = DateTime.now();
    final item = draft.copyWith(id: await _nextId(), createdAt: now, updatedAt: now);
    final items = [..._cache ?? await getAll()];
    items.add(item);
    await _saveAll(items);
    return item;
  }

  Future<Course> update(Course updated) async {
    final items = [..._cache ?? await getAll()];
    final index = items.indexWhere((item) => item.id == updated.id);
    if (index < 0) throw StateError('课程不存在或已被删除');
    _ensureValid(updated);
    final item = updated.copyWith(updatedAt: DateTime.now());
    items[index] = item;
    await _saveAll(items);
    return item;
  }

  Future<void> delete(int id) async {
    final items = [..._cache ?? await getAll()];
    items.removeWhere((item) => item.id == id);
    await _saveAll(items);
  }

  void _ensureValid(Course course) {
    final errors = <String>[];
    if (course.title.trim().isEmpty) errors.add('课程名不能为空');
    if (course.weekday < 1 || course.weekday > 7) errors.add('星期取值非法');
    if (course.startPeriod < 1 || course.endPeriod < course.startPeriod) {
      errors.add('节次区间不合法');
    }
    if (course.weeksSpec.isEmpty) errors.add('周次信息无法解析');
    if (errors.isNotEmpty) throw FormatException(errors.join('\n'));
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
    final outcome = ImportOutcome();
    final items = [..._cache ?? await getAll()];
    final existing = {
      for (final item in items)
        _importKey(item.title, item.weekday, item.startPeriod, item.location),
    };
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
      if (weekday == null) {
        outcome.addSkip(title, '星期待确认：原文没有标出星期几');
        continue;
      }
      // 地点不是导入的硬性条件：没写地点/标了"未排地点"也照常导入（存 null，显示"地点待确认"）
      final rawLocation = (row.location ?? '').trim();
      final location = rawLocation.isEmpty || kUnplacedLocations.contains(rawLocation)
          ? null
          : rawLocation;
      final spec = row.weeksSpec;
      if (spec == null || spec.isEmpty) {
        outcome.addSkip(title, row.weeksText == null || row.weeksText!.isEmpty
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

      final key = _importKey(title, weekday, placed.startPeriod, location);
      outcome.occurrences += 1;
      if (existing.contains(key)) {
        outcome.duplicates += 1;
        continue;
      }
      existing.add(key);
      final item = Course(
        id: await _nextId(),
        title: title,
        weekday: weekday,
        startPeriod: placed.startPeriod,
        endPeriod: placed.endPeriod,
        weeksSpec: spec,
        weeksText: spec.label(),
        location: location,
        teacher: (row.teacher ?? '').trim().isEmpty ? null : row.teacher!.trim(),
        sourceFilename: sourceFilename,
        createdAt: now,
        updatedAt: now,
      );
      items.add(item);
      outcome.created += 1;
    }

    if (outcome.created > 0) await _saveAll(items);
    return outcome;
  }

  static String _importKey(String title, int weekday, int startPeriod, String? location) =>
      '$title|$weekday|$startPeriod|${location ?? ''}';

  /// 存量迁移：把旧版按周展开导入的散日程（extractedBy == 'timetable'）
  /// 按「标题 + 星期 + 起止时刻 + 地点」合并成课程实体并删除原日程。
  ///
  /// * 未配置学期起点时跳过且不设标记（配置后下次启动重试）；
  /// * 成功后设置 `store.courses_migrated_v1`，重复执行空转。
  Future<void> migrateFromSchedules(LocalScheduleStore scheduleStore) async {
    final prefs = await _prefs();
    if (prefs.getBool(_kMigrated) == true) return;
    final termStart = await LocalSettingsStore.loadTermStart();
    if (termStart == null) return;
    final periodMap = await LocalSettingsStore.resolvePeriodMap();

    final schedules = await scheduleStore.getAll();
    final imported = schedules
        .where((item) =>
            item.extractedBy == 'timetable' && item.type == ScheduleType.course)
        .toList();
    if (imported.isEmpty) {
      await prefs.setBool(_kMigrated, true);
      return;
    }

    // 分组：同一门课的散日程共享 标题|星期|起止时刻|地点
    final groups = <String, List<Schedule>>{};
    for (final item in imported) {
      final key = '${item.title}|${item.startTime.weekday}'
          '|${_clockOf(item.startTime)}|${_clockOf(item.endTime)}'
          '|${item.location ?? ''}';
      groups.putIfAbsent(key, () => []).add(item);
    }

    final termMonday = _mondayOf(termStart);
    final now = DateTime.now();
    final courses = [..._cache ?? await getAll()];
    final removedScheduleIds = <int>[];

    for (final entry in groups.entries) {
      final items = entry.value;
      final first = items.first;

      // 周号反算：日期所在周相对学期第 1 周
      final weekSet = <int>{};
      var valid = true;
      for (final item in items) {
        final diffDays =
            _mondayOf(item.startTime).difference(termMonday).inDays;
        if (diffDays < 0 || diffDays % 7 != 0) {
          valid = false;
          break;
        }
        final weekNo = diffDays ~/ 7 + 1;
        if (weekNo < 1 || weekNo > kMaxWeek) {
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
        if (mapEntry.value.$1 == _clockOf(first.startTime)) startPeriod = mapEntry.key;
        if (mapEntry.value.$2 == _clockOf(first.endTime)) endPeriod = mapEntry.key;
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
      courses.add(Course(
        id: await _nextId(),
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
      ));
      removedScheduleIds.addAll(items.map((item) => item.id));
    }

    if (removedScheduleIds.isNotEmpty) {
      await _saveAll(courses);
      await scheduleStore.bulkDelete(removedScheduleIds);
    }
    await prefs.setBool(_kMigrated, true);
  }
}
