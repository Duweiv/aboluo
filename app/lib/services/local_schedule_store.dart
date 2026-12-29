/// 普通日程存储在本地 SQLite 中，与课程共享数据库。
library;

import 'package:sqflite/sqflite.dart';

import '../models/extraction.dart';
import '../models/schedule.dart';
import 'app_database.dart';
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
  /// 保留旧接口的 forceReload 参数。读取均直达 SQLite，不再缓存整份列表。
  Future<List<Schedule>> getAll({bool forceReload = false}) async {
    final db = await AppDatabase.instance;
    final rows = await db.query('schedules', orderBy: 'id');
    return List.unmodifiable(rows.map(AppDatabase.readSchedule));
  }

  void _ensureValid(Schedule item) {
    final report = validateSchedulePayload(item.toPayload());
    if (!report.ok) {
      throw FormatException(report.errors.join('\n'));
    }
  }

  Future<Schedule> create(Schedule draft) async {
    _ensureValid(draft);
    final db = await AppDatabase.instance;
    final now = DateTime.now();
    final item = draft.copyWith(createdAt: now, updatedAt: now);
    final id = await db.insert(
      'schedules',
      AppDatabase.scheduleRow(item)..remove('id'),
    );
    return item.copyWith(id: id);
  }

  Future<Schedule> update(Schedule updated) async {
    _ensureValid(updated);
    final db = await AppDatabase.instance;
    final item = updated.copyWith(updatedAt: DateTime.now());
    final count = await db.update(
      'schedules',
      AppDatabase.scheduleRow(item)..remove('id'),
      where: 'id = ?',
      whereArgs: [item.id],
    );
    if (count == 0) throw StateError('日程不存在或已被删除');
    return item;
  }

  Future<void> delete(int id) async {
    final db = await AppDatabase.instance;
    await db.delete('schedules', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> bulkDelete(List<int> ids) async {
    if (ids.isEmpty) return 0;
    final db = await AppDatabase.instance;
    return db.transaction((txn) async {
      // 兼容 SQLite 的绑定参数数量上限。
      var deleted = 0;
      for (var i = 0; i < ids.length; i += 500) {
        final chunk = ids.skip(i).take(500).toList();
        deleted += await txn.delete(
          'schedules',
          where: 'id IN (${List.filled(chunk.length, '?').join(',')})',
          whereArgs: chunk,
        );
      }
      return deleted;
    });
  }

  /// 批量新建，非法项不写入，按原顺序返回错误原因。
  Future<(int, List<String>)> bulkCreate(List<ScheduleDraft> drafts) async {
    final valid = <ScheduleDraft>[];
    final errors = <String>[];
    for (final draft in drafts) {
      final report = validateSchedulePayload(draft.toPayload());
      if (report.ok) {
        valid.add(draft);
      } else {
        errors.add('${draft.title}：${report.errors.join('；')}');
      }
    }
    await bulkCreateInternal(valid);
    return (valid.length, errors);
  }

  /// 按标题和开始时间幂等导入。读取去重键与批量插入在同一事务内。
  Future<ImportOutcome> importDrafts(List<ScheduleDraft> drafts) async {
    final db = await AppDatabase.instance;
    return db.transaction((txn) async {
      final rows =
          await txn.query('schedules', columns: ['title', 'start_time']);
      final existing = {
        for (final row in rows) (row['title'], row['start_time']),
      };
      final outcome = ImportOutcome()..occurrences = drafts.length;
      final pending = <ScheduleDraft>[];
      for (final draft in drafts) {
        final key = (draft.title, Schedule.formatApiTime(draft.startTime));
        if (existing.add(key)) {
          pending.add(draft);
        } else {
          outcome.duplicates++;
        }
      }
      await _writeDrafts(txn, pending);
      outcome.created = pending.length;
      return outcome;
    });
  }

  Future<void> bulkCreateInternal(
    List<ScheduleDraft> drafts, {
    String? sourceFilename,
  }) async {
    if (drafts.isEmpty) return;
    final db = await AppDatabase.instance;
    await _writeDrafts(db, drafts, sourceFilename: sourceFilename);
  }

  Future<void> _writeDrafts(
    DatabaseExecutor db,
    List<ScheduleDraft> drafts, {
    String? sourceFilename,
  }) async {
    if (drafts.isEmpty) return;
    final batch = db.batch();
    final now = DateTime.now();
    for (final draft in drafts) {
      final item = Schedule(
        id: 0,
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
      batch.insert('schedules', AppDatabase.scheduleRow(item)..remove('id'));
    }
    await batch.commit(noResult: true);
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
