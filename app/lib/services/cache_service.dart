import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/schedule.dart';

/// 日程本地缓存。
///
/// 作用有两个：
///   1. App 冷启动时先用缓存渲染，避免白屏；
///   2. 断网时仍能看到上次同步的日程（只读）。
class CacheService {
  static const String _kSchedules = 'cache.schedules';
  static const String _kSyncedAt = 'cache.synced_at';

  static Future<List<Schedule>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kSchedules);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(Schedule.fromJson)
          .toList();
    } on FormatException {
      return const [];
    }
  }

  static Future<void> save(List<Schedule> schedules) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = schedules.map((item) => item.toCacheJson()).toList();
    await prefs.setString(_kSchedules, jsonEncode(payload));
    await prefs.setString(_kSyncedAt, DateTime.now().toIso8601String());
  }

  static Future<DateTime?> syncedAt() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kSyncedAt);
    if (raw == null) return null;
    return DateTime.tryParse(raw);
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kSchedules);
    await prefs.remove(_kSyncedAt);
  }
}