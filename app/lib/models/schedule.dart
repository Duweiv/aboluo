import 'package:flutter/material.dart';

import 'course_exception.dart';

/// copyWith 的"未传参"哨兵，用于区分"不修改 notes"与"把 notes 置空"
const Object _unset = Object();

/// 日程类型，取值与原后端 `ScheduleType` 枚举保持一致。
enum ScheduleType {
  course('course', '课程', Color(0xFF3B6CF6)),
  homework('homework', '作业', Color(0xFF10B981)),
  task('task', '任务', Color(0xFF8B5CF6)),
  exam('exam', '考试', Color(0xFFEF4444)),
  activity('activity', '活动', Color(0xFFF59E0B)),
  other('other', '其他', Color(0xFF64748B));

  const ScheduleType(this.value, this.label, this.color);

  /// 与后端交互时使用的字符串值
  final String value;

  /// 中文展示名
  final String label;

  /// 日历/标签使用的颜色
  final Color color;

  static ScheduleType fromValue(String? raw) {
    if (raw == null) return ScheduleType.other;
    for (final type in ScheduleType.values) {
      if (type.value == raw) return type;
    }
    // 兼容后端可能返回的别名
    switch (raw) {
      case 'class':
      case 'lecture':
        return ScheduleType.course;
      case 'assignment':
      case 'deadline':
        return ScheduleType.homework;
      case 'event':
        return ScheduleType.activity;
      default:
        return ScheduleType.other;
    }
  }
}

/// 一条日程。
///
/// 时间统一使用"本地时间的无时区 DateTime"（与后端 SQLite 存储一致），
/// 因此解析时如果拿到带 Z 的 UTC 字符串，需要转成本地时间。
class Schedule {
  const Schedule({
    required this.id,
    required this.title,
    required this.type,
    required this.startTime,
    required this.endTime,
    this.location,
    this.notes,
    this.remindEnabled = true,
    this.remindMinutes = 15,
    this.extractedBy,
    this.sourceSnippet,
    this.sourceFilename,
    this.createdAt,
    this.updatedAt,
    this.courseSourceWeek,
    this.courseException,
  });

  final int id;
  final String title;
  final ScheduleType type;
  final DateTime startTime;
  final DateTime endTime;
  final String? location;
  final String? notes;
  final bool remindEnabled;
  final int remindMinutes;

  /// 来源：manual / llm / heuristic
  final String? extractedBy;

  /// 提取时的原文片段（提取来源为文本/文件时保留，便于回溯）
  final String? sourceSnippet;
  final String? sourceFilename;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// 仅虚拟课程实例携带，跨周调课后仍能定位原始课次。普通日程不持久化这些字段。
  final int? courseSourceWeek;
  final CourseException? courseException;

  /// 时长（分钟）
  int get durationMinutes => endTime.difference(startTime).inMinutes;

  /// 提醒触发时间；未开启提醒时为 null
  DateTime? get remindAt =>
      remindEnabled ? startTime.subtract(Duration(minutes: remindMinutes)) : null;

  /// 是否已过期
  bool get isPast => endTime.isBefore(DateTime.now());

  static DateTime _parseTime(String? raw) {
    if (raw == null || raw.isEmpty) {
      throw const FormatException('缺少时间字段');
    }
    final parsed = DateTime.parse(raw);
    // 后端约定返回本地朴素时间；若带时区则转换为本地时间
    return parsed.isUtc ? parsed.toLocal() : parsed;
  }

  factory Schedule.fromJson(Map<String, dynamic> json) {
    return Schedule(
      id: (json['id'] as num).toInt(),
      title: (json['title'] ?? '').toString(),
      type: ScheduleType.fromValue(json['type'] as String?),
      startTime: _parseTime(json['start_time'] as String?),
      endTime: _parseTime(json['end_time'] as String?),
      location: json['location'] as String?,
      notes: json['notes'] as String?,
      remindEnabled: json['remind_enabled'] as bool? ?? true,
      remindMinutes: (json['remind_minutes'] as num?)?.toInt() ?? 15,
      extractedBy: json['extracted_by'] as String?,
      sourceSnippet: json['source_snippet'] as String?,
      sourceFilename: json['source_filename'] as String?,
      createdAt: json['created_at'] == null
          ? null
          : DateTime.tryParse(json['created_at'] as String),
      updatedAt: json['updated_at'] == null
          ? null
          : DateTime.tryParse(json['updated_at'] as String),
    );
  }

  /// 提交给后端的最小字段集合。
  ///
  /// 后端 `ScheduleCreate` 设置了 `extra="forbid"`，
  /// 因此绝不能把 id / duration_minutes / type_label 等计算字段带上。
  Map<String, dynamic> toPayload({
    bool includeExtractedBy = false,
  }) {
    return {
      'title': title,
      'type': type.value,
      'start_time': formatApiTime(startTime),
      'end_time': formatApiTime(endTime),
      'location': location,
      'notes': notes,
      'remind_enabled': remindEnabled,
      'remind_minutes': remindMinutes,
      if (includeExtractedBy && extractedBy != null) 'extracted_by': extractedBy,
    };
  }

  /// 写入本地存储用的完整结构（包含全部字段，便于完全还原）
  Map<String, dynamic> toCacheJson() => {
        'id': id,
        'title': title,
        'type': type.value,
        'start_time': formatApiTime(startTime),
        'end_time': formatApiTime(endTime),
        'location': location,
        'notes': notes,
        'remind_enabled': remindEnabled,
        'remind_minutes': remindMinutes,
        'extracted_by': extractedBy,
        'source_snippet': sourceSnippet,
        'source_filename': sourceFilename,
        if (createdAt != null) 'created_at': formatApiTime(createdAt!),
        if (updatedAt != null) 'updated_at': formatApiTime(updatedAt!),
      };

  Schedule copyWith({
    int? id,
    String? title,
    ScheduleType? type,
    DateTime? startTime,
    DateTime? endTime,
    String? location,
    Object? notes = _unset,
    bool? remindEnabled,
    int? remindMinutes,
    String? extractedBy,
    String? sourceSnippet,
    String? sourceFilename,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Schedule(
      id: id ?? this.id,
      title: title ?? this.title,
      type: type ?? this.type,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      location: location ?? this.location,
      notes: notes == _unset ? this.notes : notes as String?,
      remindEnabled: remindEnabled ?? this.remindEnabled,
      remindMinutes: remindMinutes ?? this.remindMinutes,
      extractedBy: extractedBy ?? this.extractedBy,
      sourceSnippet: sourceSnippet ?? this.sourceSnippet,
      sourceFilename: sourceFilename ?? this.sourceFilename,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      courseSourceWeek: courseSourceWeek,
      courseException: courseException,
    );
  }

  /// 后端与 ICU 都接受 `YYYY-MM-DDTHH:MM:SS`（本地时间无时区）
  static String formatApiTime(DateTime value) {
    final local = value.isUtc ? value.toLocal() : value;
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}T'
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}:'
        '${local.second.toString().padLeft(2, '0')}';
  }
}
