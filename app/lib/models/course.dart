import '../services/weeks.dart';

/// copyWith 的"未传参"哨兵，用于区分"不修改"与"置空"
const Object _unset = Object();

/// 一门课程——课表实体（区别于按周展开的具体日程）。
///
/// 一门课只存一份：星期 + 节次区间 + 周次集合。**不存起止时刻**，
/// 渲染与提醒时按节次对照表（`LocalSettingsStore.resolvePeriodMap`）推导，
/// 因此修改作息设置后整门课自动跟随。
class Course {
  const Course({
    required this.id,
    required this.title,
    required this.weekday,
    required this.startPeriod,
    required this.endPeriod,
    required this.weeksSpec,
    this.weeksText = '',
    this.location,
    this.teacher,
    this.remindEnabled = true,
    this.remindMinutes = 15,
    this.sourceFilename,
    this.createdAt,
    this.updatedAt,
  });

  final int id;

  /// 课程名（配色按课名哈希，见 `courseBlockColor`）
  final String title;

  /// 1=周一 … 7=周日
  final int weekday;

  /// 起始节（含）
  final int startPeriod;

  /// 结束节（含）
  final int endPeriod;

  /// 周次集合（哪几周上课）
  final WeekSpec weeksSpec;

  /// 归一化后的周次原文（核对与展示用，如 `第1-16周`）
  final String weeksText;

  final String? location;
  final String? teacher;
  final bool remindEnabled;
  final int remindMinutes;

  /// 导入来源 PDF 文件名（手动新建为 null）
  final String? sourceFilename;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory Course.fromJson(Map<String, dynamic> json) {
    final weeks = ((json['weeks'] as List?) ?? const [])
        .whereType<num>()
        .map((value) => value.toInt())
        .toList();
    final text = (json['weeks_text'] ?? '').toString();
    // 优先按原文重新解析（保留单双周等语义），解析不出时退回周号列表
    var spec = parseWeeks(text.isEmpty ? null : text);
    if (spec.isEmpty && weeks.isNotEmpty) {
      spec = WeekSpec(
        weeks: weeks,
        start: weeks.first,
        end: weeks.last,
        text: text,
      );
    }
    return Course(
      id: (json['id'] as num).toInt(),
      title: (json['title'] ?? '').toString(),
      weekday: (json['weekday'] as num? ?? 1).toInt(),
      startPeriod: (json['start_period'] as num? ?? 1).toInt(),
      endPeriod: (json['end_period'] as num? ?? 1).toInt(),
      weeksSpec: spec,
      weeksText: text,
      location: json['location'] as String?,
      teacher: json['teacher'] as String?,
      remindEnabled: json['remind_enabled'] as bool? ?? true,
      remindMinutes: (json['remind_minutes'] as num?)?.toInt() ?? 15,
      sourceFilename: json['source_filename'] as String?,
      createdAt: json['created_at'] == null
          ? null
          : DateTime.tryParse(json['created_at'] as String),
      updatedAt: json['updated_at'] == null
          ? null
          : DateTime.tryParse(json['updated_at'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'weekday': weekday,
        'start_period': startPeriod,
        'end_period': endPeriod,
        'weeks': weeksSpec.weeks,
        'weeks_text': weeksText,
        'location': location,
        'teacher': teacher,
        'remind_enabled': remindEnabled,
        'remind_minutes': remindMinutes,
        if (sourceFilename != null) 'source_filename': sourceFilename,
        if (createdAt != null)
          'created_at': createdAt!.toIso8601String(),
        if (updatedAt != null)
          'updated_at': updatedAt!.toIso8601String(),
      };

  Course copyWith({
    int? id,
    String? title,
    int? weekday,
    int? startPeriod,
    int? endPeriod,
    WeekSpec? weeksSpec,
    String? weeksText,
    Object? location = _unset,
    Object? teacher = _unset,
    bool? remindEnabled,
    int? remindMinutes,
    Object? sourceFilename = _unset,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Course(
      id: id ?? this.id,
      title: title ?? this.title,
      weekday: weekday ?? this.weekday,
      startPeriod: startPeriod ?? this.startPeriod,
      endPeriod: endPeriod ?? this.endPeriod,
      weeksSpec: weeksSpec ?? this.weeksSpec,
      weeksText: weeksText ?? this.weeksText,
      location: location == _unset ? this.location : location as String?,
      teacher: teacher == _unset ? this.teacher : teacher as String?,
      remindEnabled: remindEnabled ?? this.remindEnabled,
      remindMinutes: remindMinutes ?? this.remindMinutes,
      sourceFilename: sourceFilename == _unset
          ? this.sourceFilename
          : sourceFilename as String?,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
