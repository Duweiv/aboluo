/// 提醒提前量候选项（分钟 → 中文描述）。
///
/// 后端限制最大 10080 分钟（7 天），这里保持一致。
class RemindOption {
  const RemindOption(this.minutes, this.label);

  final int minutes;
  final String label;
}

const List<RemindOption> kRemindOptions = [
  RemindOption(5, '提前 5 分钟'),
  RemindOption(15, '提前 15 分钟'),
  RemindOption(30, '提前 30 分钟'),
  RemindOption(60, '提前 1 小时'),
  RemindOption(120, '提前 2 小时'),
  RemindOption(720, '提前 12 小时'),
  RemindOption(1440, '提前 1 天'),
  RemindOption(2880, '提前 2 天'),
  RemindOption(10080, '提前 1 周'),
];

/// 表单里允许提交给后端的字段白名单。
///
/// 后端 `ScheduleCreate` 使用 `extra="forbid"`，任何多余字段都会 422，
/// 因此构造载荷时统一走这个白名单过滤。
const Set<String> kSchedulePayloadKeys = {
  'title',
  'type',
  'start_time',
  'end_time',
  'location',
  'notes',
  'remind_enabled',
  'remind_minutes',
  'extracted_by',
  'source_snippet',
  'source_filename',
};

Map<String, dynamic> filterSchedulePayload(Map<String, dynamic> raw) {
  return Map<String, dynamic>.fromEntries(
    raw.entries.where((entry) => kSchedulePayloadKeys.contains(entry.key)),
  );
}