import 'schedule.dart';

/// 提取引擎信息
class ExtractionStats {
  const ExtractionStats({
    this.engine = 'unknown',
    this.model,
    this.elapsedMs = 0,
    this.inputChars = 0,
  });

  /// llm / heuristic
  final String engine;
  final String? model;
  final int elapsedMs;
  final int inputChars;

  String get engineLabel => engine == 'llm' ? '大模型（${model ?? '未知'}）' : '本地规则引擎';

  factory ExtractionStats.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ExtractionStats();
    return ExtractionStats(
      engine: (json['engine'] ?? 'unknown').toString(),
      model: json['model'] as String?,
      elapsedMs: (json['elapsed_ms'] as num?)?.toInt() ?? 0,
      inputChars: (json['input_chars'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 提取出来的"草稿"日程：还没有 id，用户确认后才入库
class ScheduleDraft {
  ScheduleDraft({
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
    this.durationMinutes,
  });

  final String title;
  final ScheduleType type;
  final DateTime startTime;
  final DateTime endTime;
  String? location;
  String? notes;
  bool remindEnabled;
  int remindMinutes;
  final String? extractedBy;
  final String? sourceSnippet;
  final int? durationMinutes;

  factory ScheduleDraft.fromJson(Map<String, dynamic> json) {
    DateTime parse(String key) {
      final raw = json[key] as String?;
      if (raw == null || raw.isEmpty) return DateTime.now();
      final value = DateTime.parse(raw);
      return value.isUtc ? value.toLocal() : value;
    }

    return ScheduleDraft(
      title: (json['title'] ?? '').toString(),
      type: ScheduleType.fromValue(json['type'] as String?),
      startTime: parse('start_time'),
      endTime: parse('end_time'),
      location: json['location'] as String?,
      notes: json['notes'] as String?,
      remindEnabled: json['remind_enabled'] as bool? ?? true,
      remindMinutes: (json['remind_minutes'] as num?)?.toInt() ?? 15,
      extractedBy: json['extracted_by'] as String?,
      sourceSnippet: json['source_snippet'] as String?,
      durationMinutes: (json['duration_minutes'] as num?)?.toInt(),
    );
  }

  /// 转成后端 `ScheduleCreate` 接受的载荷（剔除计算字段）
  Map<String, dynamic> toPayload() => {
        'title': title,
        'type': type.value,
        'start_time': Schedule.formatApiTime(startTime),
        'end_time': Schedule.formatApiTime(endTime),
        'location': location,
        'notes': notes,
        'remind_enabled': remindEnabled,
        'remind_minutes': remindMinutes,
        if (extractedBy != null) 'extracted_by': extractedBy,
        if (sourceSnippet != null) 'source_snippet': sourceSnippet,
      };
}

/// 被丢弃的候选项（例如缺少标题）
class RejectedDraft {
  const RejectedDraft({required this.reason, this.snippet});

  final String reason;
  final String? snippet;

  factory RejectedDraft.fromJson(Map<String, dynamic> json) => RejectedDraft(
        reason: (json['reason'] ?? '无法解析').toString(),
        snippet: json['snippet'] as String?,
      );
}

/// 一次提取的完整结果
class ExtractionResult {
  const ExtractionResult({
    required this.items,
    required this.rejected,
    required this.warnings,
    required this.stats,
    this.saved = const [],
  });

  final List<ScheduleDraft> items;
  final List<RejectedDraft> rejected;
  final List<String> warnings;
  final ExtractionStats stats;

  /// `save=true` 时后端直接入库的日程
  final List<Schedule> saved;

  bool get isEmpty => items.isEmpty;

  factory ExtractionResult.fromJson(Map<String, dynamic> json) {
    return ExtractionResult(
      items: ((json['items'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ScheduleDraft.fromJson)
          .toList(),
      rejected: ((json['rejected'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(RejectedDraft.fromJson)
          .toList(),
      warnings: ((json['warnings'] as List?) ?? const []).map((e) => e.toString()).toList(),
      stats: ExtractionStats.fromJson(json['stats'] as Map<String, dynamic>?),
      saved: ((json['saved'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(Schedule.fromJson)
          .toList(),
    );
  }
}

/// 单条字段错误
class ValidationIssue {
  const ValidationIssue({required this.loc, required this.msg, this.type});

  final List<String> loc;
  final String msg;
  final String? type;

  String get field => loc.where((e) => e != 'body').join('.');

  @override
  String toString() => field.isEmpty ? msg : '$field：$msg';

  factory ValidationIssue.fromJson(Map<String, dynamic> json) => ValidationIssue(
        loc: ((json['loc'] as List?) ?? const []).map((e) => e.toString()).toList(),
        msg: (json['msg'] ?? '').toString(),
        type: json['type'] as String?,
      );
}

/// `/api/schedules/validate` 的返回
class ValidationReport {
  const ValidationReport({required this.ok, this.errors = const [], this.normalized});

  final bool ok;
  final List<ValidationIssue> errors;
  final Map<String, dynamic>? normalized;

  factory ValidationReport.fromJson(Map<String, dynamic> json) => ValidationReport(
        ok: json['ok'] as bool? ?? false,
        errors: ((json['errors'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ValidationIssue.fromJson)
            .toList(),
        normalized: json['normalized'] as Map<String, dynamic>?,
      );
}