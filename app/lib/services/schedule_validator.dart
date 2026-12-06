/// 本地校验规则——与原后端 `backend/app/schemas.py` 完全一致
/// （原 `/api/schedules/validate` 的等价实现）。
library;

import '../models/schedule.dart';

/// 单条字段错误（与后端 FieldError 结构对齐）
class FieldIssue {
  const FieldIssue(this.loc, this.msg);

  final String loc;
  final String msg;

  @override
  String toString() => '$loc：$msg';
}

/// 校验结果：ok = 通过；normalized 为清洗后的字段值
class ValidationResult {
  const ValidationResult(this.ok, this.errors, this.normalized);

  final bool ok;
  final List<FieldIssue> errors;
  final Map<String, dynamic> normalized;
}

/// 单条日程最长允许的时间跨度（天）
const int kMaxDurationDays = 31;

/// 提前提醒时长上限：7 天
const int kMaxRemindMinutes = 7 * 24 * 60;

/// 校验一份日程字段；返回 [ValidationResult]。
///
/// [normalized] 是与输入键名一致、清洗过空白与默认值的副本，
/// 供直接构造 [Schedule] 使用。
ValidationResult validateSchedulePayload(Map<String, dynamic> payload) {
  final errors = <FieldIssue>[];
  final normalized = <String, dynamic>{};

  // ---- title ----
  final rawTitle = payload['title'];
  final title = (rawTitle is String) ? rawTitle.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).join(' ') : '';
  if (title.isEmpty) {
    errors.add(const FieldIssue('title', '标题不能为空白'));
  } else if (title.length > 200) {
    errors.add(FieldIssue('title', '标题最长 200 字（当前 ${title.length} 字）'));
  }
  normalized['title'] = title;

  // ---- type ----
  final type = ScheduleType.fromValue(payload['type']?.toString());
  normalized['type'] = type.value;

  // ---- start / end ----
  final start = _parseFlexible(payload['start_time']);
  final end = _parseFlexible(payload['end_time']);
  if (start == null) {
    errors.add(const FieldIssue('start_time', '时间不能为空，请提供 ISO8601 或 "YYYY-MM-DD HH:MM" 格式'));
  }
  if (end == null) {
    errors.add(const FieldIssue('end_time', '时间不能为空，请提供 ISO8601 或 "YYYY-MM-DD HH:MM" 格式'));
  }
  if (start != null && end != null) {
    if (!end.isAfter(start)) {
      errors.add(const FieldIssue('end_time', '结束时间必须晚于开始时间'));
    } else if (end.difference(start) > const Duration(days: kMaxDurationDays)) {
      errors.add(FieldIssue('end_time', '单条日程跨度不能超过 $kMaxDurationDays 天'));
    }
  }
  normalized['start_time'] = start == null ? null : Schedule.formatApiTime(start);
  normalized['end_time'] = end == null ? null : Schedule.formatApiTime(end);

  // ---- location / notes ----
  String? cleanOptional(Object? value, int max, String loc) {
    if (value == null) return null;
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    if (text.length > max) {
      errors.add(FieldIssue(loc, '$loc 最长 $max 字'));
    }
    return text;
  }

  normalized['location'] = cleanOptional(payload['location'], 200, 'location');
  normalized['notes'] = cleanOptional(payload['notes'], 2000, 'notes');

  // ---- remind ----
  final remindEnabled = payload['remind_enabled'];
  normalized['remind_enabled'] = remindEnabled is bool ? remindEnabled : true;

  final rawRemind = payload['remind_minutes'];
  final remindMinutes = rawRemind is num ? rawRemind.toInt() : int.tryParse(rawRemind?.toString() ?? '');
  if (remindMinutes == null) {
    errors.add(const FieldIssue('remind_minutes', '提前提醒分钟数应为整数'));
    normalized['remind_minutes'] = 30;
  } else if (remindMinutes < 0 || remindMinutes > kMaxRemindMinutes) {
    errors.add(FieldIssue('remind_minutes', '提前提醒应在 0-$kMaxRemindMinutes 分钟之间'));
    normalized['remind_minutes'] = remindMinutes.clamp(0, kMaxRemindMinutes);
  } else {
    normalized['remind_minutes'] = remindMinutes;
  }

  return ValidationResult(errors.isEmpty, errors, normalized);
}

/// 宽松时间解析：`YYYY-MM-DD HH:MM` / `YYYY-MM-DDTHH:MM(:SS)` / 带 T 的 ISO。
DateTime? _parseFlexible(Object? value) {
  if (value is DateTime) return value;
  if (value == null) return null;
  final text = value.toString().trim();
  if (text.isEmpty) return null;

  final normalized = text
      .replaceAll('/', '-')
      .replaceAll('年', '-')
      .replaceAll('月', '-')
      .replaceAll('日', '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final parsed = DateTime.tryParse(normalized) ?? DateTime.tryParse(text);
  if (parsed == null) return null;
  return parsed.isUtc ? parsed.toLocal() : parsed;
}
