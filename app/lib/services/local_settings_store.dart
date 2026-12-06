/// 本地应用设置——学期设置（第 1 周起始日期、节次时间对照），
/// 移植自后端 `backend/app/services/settings_store.py` 的校验规则。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 节次对照表的一个条目：`3-4` → 10:00-11:40
class PeriodMapEntry {
  const PeriodMapEntry({required this.key, required this.start, required this.end});

  /// 单个节次（`"3"`）或节次区段（`"3-4"`）
  final String key;
  final String start;
  final String end;

  Map<String, dynamic> toJson() => {'key': key, 'start': start, 'end': end};

  factory PeriodMapEntry.fromJson(Map<String, dynamic> json) => PeriodMapEntry(
        key: (json['key'] ?? '').toString(),
        start: (json['start'] ?? '').toString(),
        end: (json['end'] ?? '').toString(),
      );
}

class LocalSettingsStore {
  static const String _kTermStart = 'settings.term_start_date';
  static const String _kPeriodMap = 'settings.period_map';

  // ------------------------------------------------------------------ //
  // 第 1 周起始日期
  // ------------------------------------------------------------------ //

  /// 第 1 周起始日期（约定为周一）；未配置返回 null。
  static Future<DateTime?> loadTermStart() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kTermStart);
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  static Future<void> saveTermStart(DateTime? value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value == null) {
      await prefs.remove(_kTermStart);
    } else {
      await prefs.setString(_kTermStart, value.toIso8601String().substring(0, 10));
    }
  }

  // ------------------------------------------------------------------ //
  // 节次时间对照
  // ------------------------------------------------------------------ //

  /// 读取节次对照表；未配置或内容损坏时返回空表。
  static Future<List<PeriodMapEntry>> loadPeriodMap() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPeriodMap);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final data = jsonDecode(raw);
      if (data is! List) return const [];
      return data
          .whereType<Map<String, dynamic>>()
          .map(PeriodMapEntry.fromJson)
          .where((entry) => entry.key.isNotEmpty)
          .toList();
    } on FormatException {
      return const [];
    }
  }

  /// 覆盖保存整张对照表（空列表 = 清除）。
  static Future<void> savePeriodMap(List<PeriodMapEntry> entries) async {
    final prefs = await SharedPreferences.getInstance();
    if (entries.isEmpty) {
      await prefs.remove(_kPeriodMap);
      return;
    }
    final errors = validatePeriodEntries(entries);
    if (errors.isNotEmpty) throw FormatException(errors.join('\n'));
    await prefs.setString(
      _kPeriodMap,
      jsonEncode(entries.map((entry) => entry.toJson()).toList()),
    );
  }

  /// 校验对照表；返回错误列表（指出第几行），空列表表示合法。
  ///
  /// 与后端 normalize_period_map 一致：
  /// * 键必须是 `3` 或 `3-4`；
  /// * 时间必须是 `HH:MM` 24 小时制；
  /// * 结束时间必须晚于开始时间。
  static List<String> validatePeriodEntries(List<PeriodMapEntry> entries) {
    final errors = <String>[];
    final clockRe = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');
    final keyRe = RegExp(r'^(\d{1,2})(?:\s*-\s*(\d{1,2}))?$');
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      final line = index + 1;
      if (!keyRe.hasMatch(entry.key)) {
        errors.add('第 $line 行节次键不合法：「${entry.key}」（应为 3 或 3-4）');
        continue;
      }
      if (!clockRe.hasMatch(entry.start) || !clockRe.hasMatch(entry.end)) {
        errors.add('第 $line 行时间格式应为 HH:MM，收到：${entry.start}-${entry.end}');
        continue;
      }
      if (entry.start.compareTo(entry.end) >= 0) {
        errors.add('第 $line 行结束时间必须晚于开始时间');
      }
    }
    return errors;
  }

  /// 把对照表展开成"单个节次 → (开始, 结束)"的索引。
  ///
  /// 区段只声明首尾时刻：把区段的开始用于该区段第一节课、结束用于最后一节，
  /// 中间节次同样落到这个区间——不臆造每节课的具体时刻。
  /// 移植自后端 timetable.py 的 _resolve_period_map。
  static Future<Map<int, (String, String)>> resolvePeriodMap() async {
    final entries = await loadPeriodMap();
    final resolved = <int, (String, String)>{};
    for (final entry in entries) {
      final parts = entry.key.replaceAll(' ', '').split('-');
      if (parts.isEmpty) continue;
      final start = int.tryParse(parts[0]);
      if (start == null) continue;
      if (parts.length == 1) {
        resolved[start] = (entry.start, entry.end);
      } else {
        final end = int.tryParse(parts[1]);
        if (end == null) continue;
        for (var period = start; period <= end; period++) {
          resolved.putIfAbsent(period, () => (entry.start, entry.end));
        }
      }
    }
    return resolved;
  }
}
