/// 本地日程存储——替代原 ApiClient + 后端 SQLite。
///
/// 数据以 JSON 形式持久化在 SharedPreferences 中（单机单用户，数据量百级，
/// 无需引入 sqflite 原生依赖）。接口与原 `ApiClient` 的语义一一对应：
///
/// * 新建自动分配自增 id 与 created_at/updated_at；
/// * 更新只改传入的字段并刷新 updated_at；
/// * 课表导入按 `title + 开始时间` 幂等去重（与原 `/api/timetable/import` 一致）。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/extraction.dart';
import '../models/schedule.dart';
import 'schedule_validator.dart';
import 'weeks.dart';

/// 课表导入的单行失败原因
class ImportSkip {
  const ImportSkip({required this.title, required this.reason});

  final String title;
  final String reason;
}

/// 课表导入结果（与原后端 ImportOutcome 对齐）
class ImportOutcome {
  int created = 0;
  int duplicates = 0;
  int occurrences = 0;
  final List<ImportSkip> skipped = [];

  void addSkip(String title, String reason) {
    skipped.add(ImportSkip(title: title, reason: reason));
  }
}

/// 教务系统的"没排教室"占位写法：视同没有地点
const Set<String> kUnplacedLocations = {'未排地点', '未安排', '待定', '无'};

class LocalScheduleStore {
  static const String _kSchedules = 'store.schedules';
  static const String _kNextId = 'store.next_id';

  List<Schedule>? _cache;

  Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

  Future<List<Schedule>> getAll({bool forceReload = false}) async {
    if (!forceReload && _cache != null) return List.unmodifiable(_cache!);
    final prefs = await _prefs();
    final raw = prefs.getString(_kSchedules);
    List<Schedule> items = const [];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          items = decoded
              .whereType<Map<String, dynamic>>()
              .map(Schedule.fromJson)
              .toList();
        }
      } on FormatException {
        items = const [];
      }
    }
    _cache = items;
    return List.unmodifiable(items);
  }

  Future<void> _saveAll(List<Schedule> items) async {
    _cache = items;
    final prefs = await _prefs();
    final payload = items.map((item) => item.toCacheJson()).toList();
    await prefs.setString(_kSchedules, jsonEncode(payload));
  }

  Future<int> _nextId() async {
    final prefs = await _prefs();
    final id = prefs.getInt(_kNextId) ?? 1;
    await prefs.setInt(_kNextId, id + 1);
    return id;
  }

  /// 校验不通过时抛 [FormatException]，message 为"字段：原因"换行拼接
  void _ensureValid({
    required String title,
    required ScheduleType type,
    required DateTime startTime,
    required DateTime endTime,
    String? location,
    String? notes,
    required bool remindEnabled,
    required int remindMinutes,
  }) {
    final result = validateSchedulePayload({
      'title': title,
      'type': type.value,
      'start_time': Schedule.formatApiTime(startTime),
      'end_time': Schedule.formatApiTime(endTime),
      'location': location,
      'notes': notes,
      'remind_enabled': remindEnabled,
      'remind_minutes': remindMinutes,
    });
    if (!result.ok) {
      throw FormatException(result.errors.map((e) => e.toString()).join('\n'));
    }
  }

  /// 新建一条日程（表单保存 / 提取结果逐条保存）。
  Future<Schedule> create(Schedule draft) async {
    _ensureValid(
      title: draft.title,
      type: draft.type,
      startTime: draft.startTime,
      endTime: draft.endTime,
      location: draft.location,
      notes: draft.notes,
      remindEnabled: draft.remindEnabled,
      remindMinutes: draft.remindMinutes,
    );
    final now = DateTime.now();
    final item = draft.copyWith(
      id: await _nextId(),
      createdAt: now,
      updatedAt: now,
    );
    final items = [..._cache ?? await getAll()];
    items.add(item);
    await _saveAll(items);
    return item;
  }

  /// 批量新建（提取结果一键保存）。非法项被拒绝并返回原因。
  Future<(int, List<String>)> bulkCreate(List<ScheduleDraft> drafts) async {
    final items = [..._cache ?? await getAll()];
    final errors = <String>[];
    var created = 0;
    final now = DateTime.now();
    for (final draft in drafts) {
      final result = validateSchedulePayload({
        'title': draft.title,
        'type': draft.type.value,
        'start_time': Schedule.formatApiTime(draft.startTime),
        'end_time': Schedule.formatApiTime(draft.endTime),
        'location': draft.location,
        'notes': draft.notes,
        'remind_enabled': draft.remindEnabled,
        'remind_minutes': draft.remindMinutes,
      });
      if (!result.ok) {
        errors.add('${draft.title}：${result.errors.map((e) => e.toString()).join('；')}');
        continue;
      }
      final item = Schedule(
        id: await _nextId(),
        title: draft.title,
        type: draft.type,
        startTime: draft.startTime,
        endTime: draft.endTime,
        location: draft.location,
        notes: draft.notes,
        remindEnabled: draft.remindEnabled,
        remindMinutes: draft.remindMinutes,
        extractedBy: draft.extractedBy,
        sourceSnippet: draft.sourceSnippet,
        createdAt: now,
        updatedAt: now,
      );
      items.add(item);
      created += 1;
    }
    if (created > 0) await _saveAll(items);
    return (created, errors);
  }

  /// 整体更新一条日程；[id] 不存在时抛 StateError。
  Future<Schedule> update(Schedule updated) async {
    final items = [..._cache ?? await getAll()];
    final index = items.indexWhere((item) => item.id == updated.id);
    if (index < 0) throw StateError('日程不存在或已被删除');
    _ensureValid(
      title: updated.title,
      type: updated.type,
      startTime: updated.startTime,
      endTime: updated.endTime,
      location: updated.location,
      notes: updated.notes,
      remindEnabled: updated.remindEnabled,
      remindMinutes: updated.remindMinutes,
    );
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

  Future<int> bulkDelete(List<int> ids) async {
    final idSet = ids.toSet();
    final items = [..._cache ?? await getAll()];
    final remaining = items.where((item) => !idSet.contains(item.id)).toList();
    final deleted = items.length - remaining.length;
    if (deleted > 0) await _saveAll(remaining);
    return deleted;
  }

  /// 按 title + 开始时间幂等导入提取/课表生成的草稿（与网页端导入语义一致）。
  Future<ImportOutcome> importDrafts(List<ScheduleDraft> drafts) async {
    final outcome = ImportOutcome();
    final items = [..._cache ?? await getAll()];
    final existing = {
      for (final item in items) '${item.title}|${Schedule.formatApiTime(item.startTime)}',
    };
    final now = DateTime.now();
    for (final draft in drafts) {
      final key = '${draft.title}|${Schedule.formatApiTime(draft.startTime)}';
      outcome.occurrences += 1;
      if (existing.contains(key)) {
        outcome.duplicates += 1;
        continue;
      }
      final item = Schedule(
        id: await _nextId(),
        title: draft.title,
        type: draft.type,
        startTime: draft.startTime,
        endTime: draft.endTime,
        location: draft.location,
        notes: draft.notes,
        remindEnabled: draft.remindEnabled,
        remindMinutes: draft.remindMinutes,
        extractedBy: draft.extractedBy,
        sourceSnippet: draft.sourceSnippet,
        createdAt: now,
        updatedAt: now,
      );
      items.add(item);
      existing.add(key);
      outcome.created += 1;
    }
    if (outcome.created > 0) await _saveAll(items);
    return outcome;
  }

  /// 课表行展开导入——移植自后端 `timetable_import.py` 的校验与展开规则。
  ///
  /// 每行要求：标题、星期、周次、起止时间（由节次对照表补全）、上课地点；
  /// 缺任何一项的行被跳过并给出原因，不会用默认值补齐。
  Future<ImportOutcome> importTimetableRows(
    List<TimetableRowInput> rows, {
    required DateTime? termStart,
    String? sourceFilename,
    bool remindEnabled = true,
    int remindMinutes = 15,
  }) async {
    final outcome = ImportOutcome();
    if (termStart == null) {
      outcome.addSkip('（全部）', '未配置第 1 周起始日期，无法把周次换算成公历日期');
      return outcome;
    }

    final drafts = <ScheduleDraft>[];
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
      final location = (row.location ?? '').trim();
      if (location.isEmpty || kUnplacedLocations.contains(location)) {
        outcome.addSkip(title, '上课地点待确认：原文没有可用的教室，请先补全后再导入');
        continue;
      }

      final spec = row.weeksSpec;
      if (spec == null || spec.isEmpty) {
        outcome.addSkip(title, row.weeksText == null || row.weeksText!.isEmpty
            ? '周次待确认：原文没有解析出周次'
            : '周次信息缺失或无法解析');
        continue;
      }

      final (days, warning) = expandDates(spec, termStart, weekday);
      if (warning != null) {
        outcome.addSkip(title, warning);
        continue;
      }

      final notesParts = <String>[
        if (row.teacher != null && row.teacher!.isNotEmpty) '教师：${row.teacher}',
        if (row.teachingClass != null && row.teachingClass!.isNotEmpty)
          '教学班：${row.teachingClass}',
        '周次：${spec.label()}',
      ];

      for (final day in days) {
        final startAt = combineDateTime(day, row.startTime!);
        final endAt = combineDateTime(day, row.endTime!);
        outcome.occurrences += 1;
        drafts.add(
          ScheduleDraft(
            title: title,
            type: ScheduleType.course,
            startTime: startAt,
            endTime: endAt,
            location: location,
            notes: notesParts.isEmpty
                ? null
                : notesParts.join('；'),
            remindEnabled: remindEnabled,
            remindMinutes: remindMinutes,
            extractedBy: 'timetable',
            sourceSnippet: null,
          ),
        );
      }
    }

    // 幂等去重走 importDrafts；导入结果要反映"展开后的重复"
    final items = [..._cache ?? await getAll()];
    final existing = {
      for (final item in items) '${item.title}|${Schedule.formatApiTime(item.startTime)}',
    };
    final saved = <ScheduleDraft>[];
    for (final draft in drafts) {
      final key = '${draft.title}|${Schedule.formatApiTime(draft.startTime)}';
      if (existing.contains(key)) {
        outcome.duplicates += 1;
        continue;
      }
      existing.add(key);
      saved.add(draft);
    }
    outcome.created = saved.length;
    if (saved.isNotEmpty) {
      await bulkCreateInternal(saved, sourceFilename: sourceFilename);
    }
    return outcome;
  }

  Future<void> bulkCreateInternal(
    List<ScheduleDraft> drafts, {
    String? sourceFilename,
  }) async {
    final items = [..._cache ?? await getAll()];
    final now = DateTime.now();
    for (final draft in drafts) {
      final item = Schedule(
        id: await _nextId(),
        title: draft.title,
        type: draft.type,
        startTime: draft.startTime,
        endTime: draft.endTime,
        location: draft.location,
        notes: draft.notes,
        remindEnabled: draft.remindEnabled,
        remindMinutes: draft.remindMinutes,
        extractedBy: draft.extractedBy,
        sourceSnippet: draft.sourceSnippet,
        sourceFilename: sourceFilename,
        createdAt: now,
        updatedAt: now,
      );
      items.add(item);
    }
    await _saveAll(items);
  }
}

/// 课表导入的一行输入（来自解析结果的核对表格）。
class TimetableRowInput {
  const TimetableRowInput({
    required this.title,
    this.weekday,
    this.weeksSpec,
    this.weeksText,
    this.startTime,
    this.endTime,
    this.location,
    this.teacher,
    this.teachingClass,
  });

  final String title;
  final int? weekday;
  final WeekSpec? weeksSpec;
  final String? weeksText;
  final String? startTime;
  final String? endTime;
  final String? location;
  final String? teacher;
  final String? teachingClass;
}
