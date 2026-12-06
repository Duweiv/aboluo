/// 周次文本解析（课表专用）——移植自后端 `backend/app/utils/weeks.py`。
///
/// 支持的写法（均按"第 N 周"语义，不臆造日期）：
///
/// * `1-16周`        连续开课
/// * `1,3,5周`       指定周开课
/// * `2-16双周`      偶数周
/// * `1-15单周`      奇数周
/// * `6-10周(双)`    括号形式的单双标记（教务系统常见）
/// * `第1-16周`      带"第"字
///
/// 解析结果只包含"周次集合 + 单双 + 起止周"，**不包含任何公历日期**；
/// 日期换算统一由 [expandDates] 用调用方给出的第 1 周起始日期完成。
library;

/// 周次上限：一个学期不会超过 30 周，超出视为解析异常
const int kMaxWeek = 30;

/// 一门课的周次信息。
class WeekSpec {
  const WeekSpec({
    this.weeks = const [],
    this.start,
    this.end,
    this.parity = 'all',
    this.text = '',
  });

  /// 解析出的周次（升序、去重）
  final List<int> weeks;

  /// 起始周（无周次时为 null）
  final int? start;

  /// 结束周
  final int? end;

  /// all / odd / even
  final String parity;

  /// 归一化后的原文（保留给界面展示与核对）
  final String text;

  bool get isEmpty => weeks.isEmpty;

  String get parityLabel => const {'all': '每周', 'odd': '单周', 'even': '双周'}[parity] ?? parity;

  bool get isNotEmpty => weeks.isNotEmpty;

  /// 人类可读的周次描述，如 `第1-16周` / `第2,4,6周` / `第2-16周(双)`。
  String label() {
    if (weeks.isEmpty) return '周次【待确认】';
    final contiguous = _isContiguous(weeks);
    // 单双周是等差数列，用"起始-结束"表达更紧凑
    final stepTwo = _isStepTwo(weeks);
    String body;
    if ((contiguous || (parity != 'all' && stepTwo)) && weeks.length > 2) {
      body = '第${weeks.first}-${weeks.last}周';
    } else if (weeks.length == 1) {
      body = '第${weeks.first}周';
    } else {
      body = '第${weeks.join(',')}周';
    }
    if (parity == 'all') return body;
    return '$body(${parity == 'odd' ? '单' : '双'})';
  }

  bool _isContiguous(List<int> weeks) {
    for (var i = 1; i < weeks.length; i++) {
      if (weeks[i] != weeks[i - 1] + 1) return false;
    }
    return true;
  }

  bool _isStepTwo(List<int> weeks) {
    for (var i = 1; i < weeks.length; i++) {
      if (weeks[i] != weeks[i - 1] + 2) return false;
    }
    return true;
  }
}

/// 全角字符与各种连接符的归一化
String _normalize(String raw) {
  const fullwidthDigits = '０１２３４５６７８９';
  const halfwidthDigits = '0123456789';
  final buffer = StringBuffer();
  for (final char in raw.runes) {
    final ch = String.fromCharCode(char);
    final index = fullwidthDigits.indexOf(ch);
    if (index >= 0) {
      buffer.write(halfwidthDigits[index]);
      continue;
    }
    switch (ch) {
      case '（':
        buffer.write('(');
      case '）':
        buffer.write(')');
      case '，':
        buffer.write(',');
      case '－' || '—' || '–' || '~' || '～' || '至':
        buffer.write('-');
      case '、':
        buffer.write(',');
      default:
        buffer.write(ch);
    }
  }
  return buffer.toString();
}

/// 单双周标记：all / odd / even
String _detectParity(String raw) {
  if (RegExp(r'[(（]\s*双\s*[)）]|双周').hasMatch(raw)) return 'even';
  if (RegExp(r'[(（]\s*单\s*[)）]|单周').hasMatch(raw)) return 'odd';
  return 'all';
}

final RegExp _numberPart = RegExp(r'(\d+(?:\s*[-,]\s*\d+)*)\s*(?:[单双]\s*)?周');

/// 把周次文本解析成 [WeekSpec]；无法识别时返回空 spec（不猜）。
WeekSpec parseWeeks(String? raw) {
  if (raw == null || raw.isEmpty) return const WeekSpec();
  final text = _normalize(raw).trim();
  final parity = _detectParity(text);

  final match = _numberPart.firstMatch(text);
  if (match == null) {
    // 只有 "单周/双周" 没有数字时无法确定范围
    return WeekSpec(parity: parity, text: text);
  }

  final weeks = <int>{};
  for (final chunk in match.group(1)!.split(',')) {
    final part = chunk.trim();
    if (part.isEmpty) continue;
    if (part.contains('-')) {
      final sides = part.split('-');
      if (sides.length != 2) continue;
      final lo = int.tryParse(sides[0].trim());
      final hi = int.tryParse(sides[1].trim());
      if (lo == null || hi == null) continue;
      final low = lo <= hi ? lo : hi;
      final high = lo <= hi ? hi : lo;
      for (var week = low; week <= high; week++) {
        weeks.add(week);
      }
    } else {
      final value = int.tryParse(part);
      if (value != null) weeks.add(value);
    }
  }

  final filtered = weeks.where((week) => week >= 1 && week <= kMaxWeek).toSet();
  if (parity == 'even') {
    filtered.removeWhere((week) => week.isOdd);
  } else if (parity == 'odd') {
    filtered.removeWhere((week) => week.isEven);
  }

  final ordered = filtered.toList()..sort();
  return WeekSpec(
    weeks: ordered,
    start: ordered.isEmpty ? null : ordered.first,
    end: ordered.isEmpty ? null : ordered.last,
    parity: parity,
    text: text,
  );
}

/// 第 1 周起始日（约定为周一）+ 周次 + 星期 → 具体日期。
///
/// [weekday] 用 1=周一 … 7=周日。
DateTime weekDate(DateTime termStart, int week, int weekday) {
  return DateTime(
    termStart.year,
    termStart.month,
    termStart.day,
  ).add(Duration(days: (week - 1) * 7 + (weekday - 1)));
}

/// 展开成具体日期列表；缺少基准日期或星期时返回 `([], 提示)`，绝不猜测。
///
/// 返回 `(日期列表, 错误提示)`；成功时提示为 null。
(List<DateTime>, String?) expandDates(WeekSpec spec, DateTime? termStart, int? weekday) {
  if (spec.isEmpty) {
    return (const [], '周次信息缺失或无法解析');
  }
  if (termStart == null) {
    return (const [], '未配置第 1 周起始日期，无法换算公历日期');
  }
  if (weekday == null) {
    return (const [], '缺少星期信息，无法换算公历日期');
  }
  if (weekday < 1 || weekday > 7) {
    return (const [], '星期取值非法：$weekday');
  }
  final days = [
    for (final week in spec.weeks) weekDate(termStart, week, weekday),
  ];
  return (days, null);
}

/// 把 `2026-03-02` 的 [day] 与 `08:00` 的 [clock] 合成本地 DateTime。
DateTime combineDateTime(DateTime day, String clock) {
  final parts = clock.split(':');
  final hour = int.parse(parts[0]);
  final minute = int.parse(parts.length > 1 ? parts[1] : '0');
  return DateTime(day.year, day.month, day.day, hour, minute);
}
