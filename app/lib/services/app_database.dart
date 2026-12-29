import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import 'weeks.dart';

/// 课程和普通日程共享一个连接。并发的首次读取也只会启动一次迁移。
abstract final class AppDatabase {
  static Future<Database>? _opening;
  static String _path = 'aboluo.db';

  static Future<Database> get instance => _opening ??= _open();

  static Future<Database> _open() async {
    try {
      return await openDatabase(
        _path,
        version: 1,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: _create,
      );
    } catch (_) {
      // 不缓存失败的 Future，用户修复旧数据或释放磁盘空间后可重试。
      _opening = null;
      rethrow;
    }
  }

  @visibleForTesting
  static Future<void> resetForTest({String path = inMemoryDatabasePath}) async {
    final db = await _opening;
    await db?.close();
    _opening = null;
    _path = path;
  }

  /// sqflite 将 onCreate 和 user_version 写入放在同一事务中。
  /// 任何旧记录解析或插入失败时，两张表一起回滚，旧偏好始终原样保留。
  static Future<void> _create(Database db, int version) async {
    await db.execute('''
      CREATE TABLE courses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        weekday INTEGER NOT NULL CHECK (weekday BETWEEN 1 AND 7),
        start_period INTEGER NOT NULL CHECK (start_period > 0),
        end_period INTEGER NOT NULL CHECK (end_period >= start_period),
        weeks TEXT NOT NULL,
        weeks_text TEXT NOT NULL,
        location TEXT,
        teacher TEXT,
        remind_enabled INTEGER NOT NULL,
        remind_minutes INTEGER NOT NULL,
        source_filename TEXT,
        created_at TEXT,
        updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE schedules (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        type TEXT NOT NULL,
        start_time TEXT NOT NULL,
        end_time TEXT NOT NULL,
        location TEXT,
        notes TEXT,
        remind_enabled INTEGER NOT NULL,
        remind_minutes INTEGER NOT NULL,
        extracted_by TEXT,
        source_snippet TEXT,
        source_filename TEXT,
        created_at TEXT,
        updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE course_exceptions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        course_id INTEGER NOT NULL REFERENCES courses(id) ON DELETE CASCADE,
        source_week INTEGER NOT NULL CHECK (source_week BETWEEN 1 AND $kMaxWeek),
        kind TEXT NOT NULL CHECK (kind IN ('move', 'cancel', 'makeup')),
        target_week INTEGER CHECK (target_week BETWEEN 1 AND $kMaxWeek),
        weekday INTEGER CHECK (weekday BETWEEN 1 AND 7),
        start_period INTEGER CHECK (start_period > 0),
        end_period INTEGER CHECK (end_period >= start_period),
        location TEXT
      )
    ''');
    // 同一节原课只能调课或停课一次，另加的补课不受此约束。
    await db.execute('''
      CREATE UNIQUE INDEX one_replacement_per_class
      ON course_exceptions(course_id, source_week) WHERE kind != 'makeup'
    ''');
    await db.execute('CREATE TABLE migrations (name TEXT PRIMARY KEY)');

    final prefs = await SharedPreferences.getInstance();
    await _importLegacy(
      db,
      prefs,
      'courses',
      'store.course_next_id',
      (json) {
        // Course.fromJson 对缺失字段有默认值，迁移时不能把缺失时间猜成周一第一节。
        if (json['weekday'] is! int ||
            json['start_period'] is! int ||
            json['end_period'] is! int) {
          throw const FormatException('原课程的上课时间缺失');
        }
        final item = Course.fromJson(json);
        if (item.weeksSpec.isEmpty ||
            item.weeksSpec.weeks.any((week) => week < 1 || week > kMaxWeek) ||
            item.weekday < 1 ||
            item.weekday > 7 ||
            item.startPeriod < 1 ||
            item.endPeriod < item.startPeriod) {
          throw const FormatException('原课程的上课时间无效');
        }
        return courseRow(item);
      },
    );
    await _importLegacy(
      db,
      prefs,
      'schedules',
      'store.next_id',
      (json) => scheduleRow(Schedule.fromJson(json)),
    );
    final grouped = prefs.get(legacyGrouping);
    if (grouped != null && grouped is! bool) {
      throw const FormatException('旧版课表迁移记录异常，已保留原始数据。');
    }
    if (grouped == true) {
      await db.insert('migrations', {'name': legacyGrouping});
    }
  }

  static const legacyGrouping = 'store.courses_migrated_v1';

  static Future<void> _importLegacy(
    Database db,
    SharedPreferences prefs,
    String table,
    String counterKey,
    Map<String, Object?> Function(Map<String, dynamic>) convert,
  ) async {
    final key = 'store.$table';
    final invalid = FormatException('旧版数据 $key 无法读取，已保留原始数据，请检查后重试。');
    try {
      final raw = prefs.getString(key);
      final entries = raw == null ? const [] : jsonDecode(raw);
      if (entries is! List) throw invalid;
      final ids = <int>{};
      final batch = db.batch();
      for (final entry in entries) {
        if (entry is! Map<String, dynamic>) throw invalid;
        final id = entry['id'];
        if (id is! int || id < 1 || !ids.add(id)) throw invalid;
        if (entry['title'] is! String) throw invalid;
        batch.insert(table, convert(entry));
      }
      if (entries.isNotEmpty) await batch.apply(noResult: true);

      // 旧库可能删过最大 id，避免把已退出使用的提醒 id 分配给新条目。
      final lastId = (prefs.getInt(counterKey) ?? 1) - 1;
      if (lastId > 0) {
        if (entries.isEmpty) {
          await db.insert('sqlite_sequence', {'name': table, 'seq': lastId});
        } else {
          await db.rawUpdate(
            'UPDATE sqlite_sequence SET seq = max(seq, ?) WHERE name = ?',
            [lastId, table],
          );
        }
      }
    } on FormatException {
      throw invalid;
    } on TypeError {
      throw invalid;
    }
  }

  static Map<String, Object?> courseRow(Course course) => {
        ...course.toJson(),
        'weeks': jsonEncode(course.weeksSpec.weeks),
        'remind_enabled': course.remindEnabled ? 1 : 0,
        'source_filename': course.sourceFilename,
      };

  static Course readCourse(Map<String, Object?> row) => Course.fromJson({
        ...row,
        'weeks': jsonDecode(row['weeks'] as String),
        'remind_enabled': row['remind_enabled'] == 1,
      });

  static Map<String, Object?> scheduleRow(Schedule item) => {
        ...item.toCacheJson(),
        'remind_enabled': item.remindEnabled ? 1 : 0,
        if (item.createdAt != null)
          'created_at': item.createdAt!.toIso8601String(),
        if (item.updatedAt != null)
          'updated_at': item.updatedAt!.toIso8601String(),
      };

  static Schedule readSchedule(Map<String, Object?> row) => Schedule.fromJson({
        ...row,
        'remind_enabled': row['remind_enabled'] == 1,
      });
}
