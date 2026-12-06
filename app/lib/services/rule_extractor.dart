/// 本地规则提取引擎——移植自后端 `backend/app/services/heuristics.py`。
///
/// 只做"文本模式 → 结构化日程"的启发式解析，覆盖中文通知里最常见的写法：
///
/// ```
/// 高等数学 周一 3-4节 教学楼A301
/// 操作系统作业3  截止 11月20日 23:59
/// 明天下午 14:00-16:00 在图书馆报告厅 参加开题答辩
/// 2025年11月18日 08:00 计算机组成原理 实验楼B204
/// ```
///
/// 能力边界（刻意保守，避免"编造"日程）：
/// * 不解析复杂自然语言（如"下个月第三个周五"）；
/// * "每周一"这类重复课程只生成最近的一次，并在 warnings 中提示；
/// * 无法确定时间锚点的段落会被跳过并提示，而不是硬造一条日程。
library;

import '../models/extraction.dart';
import '../models/schedule.dart';

// ---------------------------------------------------------------------- //
// 基础常量
// ---------------------------------------------------------------------- //

const Map<String, int> _weekdayCn = {
  '一': 0,
  '二': 1,
  '三': 2,
  '四': 3,
  '五': 4,
  '六': 5,
  '日': 6,
  '天': 6,
};

/// 国内高校常见节次时间表，索引 0 对应第 1 节
const List<(int, int)> _periodTimes = [
  (8, 0),
  (8, 55),
  (10, 0),
  (10, 55),
  (14, 0),
  (14, 55),
  (16, 0),
  (16, 55),
  (19, 0),
  (19, 55),
  (20, 50),
  (21, 45),
];

/// 节次结束时刻表（与 _periodTimes 一一对应的结束分钟）
const List<(int, int)> _periodEndTimes = [
  (8, 45),
  (9, 40),
  (10, 45),
  (11, 40),
  (14, 45),
  (15, 40),
  (16, 45),
  (17, 40),
  (19, 45),
  (20, 40),
  (21, 35),
  (22, 30),
];

/// 各类型的默认时长（分钟）
int defaultDurationOf(ScheduleType type) {
  switch (type) {
    case ScheduleType.course:
      return 95;
    case ScheduleType.homework:
      return 60;
    case ScheduleType.exam:
      return 120;
    case ScheduleType.activity:
      return 90;
    case ScheduleType.task:
    case ScheduleType.other:
      return 60;
  }
}

/// 各类型的默认提醒提前量（分钟）
int defaultRemindOf(ScheduleType type) {
  switch (type) {
    case ScheduleType.course:
      return 15;
    case ScheduleType.homework:
    case ScheduleType.exam:
      return 1440;
    case ScheduleType.activity:
      return 30;
    case ScheduleType.task:
    case ScheduleType.other:
      return 15;
  }
}

// ---------------------------------------------------------------------- //
// 正则（与 Python 版一一对应）
// ---------------------------------------------------------------------- //

final RegExp _reYmd = RegExp(r'(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*[日号]?');
final RegExp _reMd = RegExp(r'(?<![\d\-/.])(\d{1,2})\s*[月/]\s*(\d{1,2})\s*[日号]?(?![\d:：])');
final RegExp _reMdDash = RegExp(r'(?<![\d/])(\d{1,2})[-.](\d{1,2})(?![\d:：节周])(?!\s*[点时])');
final RegExp _reRelative = RegExp(r'(大后天|后天|明天|明日|明晚|今晚|今天|今日)');
final RegExp _reWeekday = RegExp(r'(本|这|下|上)?\s*(?:周|星期|礼拜)\s*([一二三四五六日天])');

final RegExp _reRangeHhmm =
    RegExp(r'(\d{1,2})\s*[:：]\s*(\d{2})\s*[-~—–至到]\s*(\d{1,2})\s*[:：]\s*(\d{2})');
final RegExp _reRangeHour = RegExp(
    r'(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[点时]\s*(半|\d{1,2})?\s*分?\s*[-~—–至到]\s*'
    r'(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[点时]\s*(半|\d{1,2})?\s*分?');
final RegExp _reSingleHhmm = RegExp(r'(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[:：]\s*(\d{2})');
final RegExp _reSingleHour =
    RegExp(r'(上午|下午|晚上|中午|早上|凌晨)\s*(\d{1,2})\s*[点时](半|\d{1,2})?\s*分?');
final RegExp _rePeriodRange = RegExp(r'第?\s*(\d{1,2})\s*[-~—–至到]\s*(\d{1,2})\s*节');
final RegExp _rePeriodSingle = RegExp(r'第\s*(\d{1,2})\s*节');

final RegExp _reLocationLabel =
    RegExp(r'(?:地点|教室|上课地点|会议地点|场地|地点为)\s*[:：]?\s*([^\s，,。;；、]{2,40})');
final RegExp _reLocationHint = RegExp(
    r'([\u4e00-\u9fa5]{0,6}(?:图书馆报告厅|教学楼|实验楼|综合楼|图书馆|体育馆|报告厅|会议室|实验室|机房|教室|礼堂|操场|'
    r'活动中心|中心|广场|体育场|运动场|球场|食堂|宿舍|馆|楼)'
    r'\s*[A-Za-z]?\s*-?\s*\d{0,4}\s*[室号]?)');
final RegExp _reRoomCode = RegExp(r'(?<![A-Za-z0-9])([A-Z]\s?\d{3,4}[A-Za-z]?)(?![A-Za-z0-9])');

final RegExp _reDeadline =
    RegExp(r'截止|截至|deadline|ddl|最晚|之前提交|前提交|提交时间', caseSensitive: false);
final RegExp _reWeekly = RegExp(r'每\s*(?:周|星期|礼拜)\s*[一二三四五六日天]');

/// 类型判定关键词，顺序即优先级
final List<(ScheduleType, RegExp)> _typeKeywords = [
  (ScheduleType.exam, RegExp(r'考试|测验|期中|期末|补考|小测|quiz|exam', caseSensitive: false)),
  (
    ScheduleType.homework,
    RegExp(r'作业|实验报告|预习报告|报告(?!厅)|论文|预习|练习|提交|deadline|ddl|截止', caseSensitive: false)
  ),
  (
    ScheduleType.activity,
    RegExp(
      '会议|例会|班会|活动|社团|面试|答辩|比赛|竞赛|讲座|宣讲|培训|开题|组会|'
      '运动会|晚会|演出|展览|展演|沙龙|论坛|典礼|开幕式|闭幕式|招新|迎新|团建|聚会|'
      '志愿|参观|社会实践|观影|音乐会|读书会|分享会|升旗',
    )
  ),
  (ScheduleType.course, RegExp('课程|上课|课|节|实验课|习题课')),
];

/// 通知类文本里的装饰字符：emoji、"🕑"这类图标，以及复制时混进来的乱码字母
final RegExp _reDecoration = RegExp(
  '[\u{1F000}-\u{1FAFF}]'
  '[\u2600-\u27BF]'
  '[\u2B00-\u2BFF]'
  '[\uFE0F\u200D]'
  '[\u2190-\u21FF]'
  '[\u0100-\u02FF]'
  '[\u1E00-\u1EFF]',
  unicode: true,
);

/// 日期后面常跟的"（周六）"，删掉日期后要一起清掉
final RegExp _reWeekdayBracket = RegExp(r'[（(]\s*(?:周|星期|礼拜)[一二三四五六日天]\s*[）)]');

/// 通知类标题的常见结尾
final RegExp _reHeadlineTail = RegExp(r'(?:通知|公告|邀请函|海报|方案|安排|预告)\s*$');

/// 小节标题："一、活动基本信息"、"【学院承办四项关卡】"
final RegExp _reSectionHead = RegExp(r'^(?:[一二三四五六七八九十]+、|【[^】]{2,20}】\s*$)');

/// 标题前缀噪声：编号、"课程："、"通知：" 等
final RegExp _reLeadingIndex =
    RegExp(r'^\s*(?:[（(]?\d{1,2}[)）.、]|[①②③④⑤⑥⑦⑧⑨⑩]|[-*•·])\s*');

/// 长标签必须排在短标签前面，否则"活动名称："会被"活动："截胡
final RegExp _reLeadingLabel = RegExp(
    r'^\s*(?:活动名称|活动主题|活动时间|活动地点|会议主题|课程名称|课程|科目|事件名称|事件|事项名称|事项|'
    r'名称|主题|日期|作业|任务|活动|考试|通知|提醒|内容)\s*[:：]\s*');

/// 方括号包起来的"类型标签"不是活动名：剔除 【活动】、（会议）、[讲座] 等
final RegExp _reLabelBracket = RegExp(
    r'[【\[（(]\s*(?:活动|会议|讲座|通知|提醒|事项|课程|作业|考试|班会|组会|比赛)\s*[】\]）)]');

/// 整个标题被括号/引号包住：【迎新晚会】 → 迎新晚会
final RegExp _reWrapBracket = RegExp(r'^[【\[（(“"「『]\s*(.+?)\s*[】\]）)”"」』]$');

/// 纯属性行（时间/地点/主办…），这类行不可能是活动名
final RegExp _reAttrLine = RegExp(
    r'^\s*(?:时间|日期|活动时间|地点|活动地点|场地|教室|地址|备注|主办|承办|协办|参加人员|参会人员|面向对象|报名方式)\s*[:：]');

/// 明确的"名字"标注行
final RegExp _reNameLine =
    RegExp(r'^\s*(?:活动名称|活动主题|事件名称|事项名称|课程名称|名称|主题)\s*[:：]');

/// 标题开头单独的类型词（无冒号，靠空格分隔）："活动 社团招新" → "社团招新"
final RegExp _reLeadingBareLabel = RegExp(r'^\s*(?:活动|会议|讲座|通知|提醒)\s+(?=\S)');

final RegExp _reSeparators = RegExp(r'[|｜,，;；]+');

// ---------------------------------------------------------------------- //
// 时间解析
// ---------------------------------------------------------------------- //

/// 一行文本中解析出的时间信息。
class ParsedTime {
  ParsedTime({
    this.day,
    this.start,
    this.end,
    this.hasAnchor = false,
  });

  DateTime? day;
  DateTime? start;
  DateTime? end;
  final List<(int, int)> spans = [];
  bool hasAnchor;

  bool get hasDate => day != null;
}

DateTime? _safeDate(int year, int month, int day) {
  if (year < 1 || month < 1 || month > 12 || day < 1) return null;
  final daysInMonth = <int>[
    31,
    _isLeap(year) ? 29 : 28,
    31, 30, 31, 30, 31, 31, 30, 31, 30, 31,
  ];
  if (day > daysInMonth[month - 1]) return null;
  return DateTime(year, month, day);
}

bool _isLeap(int year) => (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;

/// 把"下午3点"这类表述中的 3 转成 15。
int _coerceHour(String? kw, int hour) {
  if ((kw == '下午' || kw == '晚上') && hour < 12) return hour + 12;
  if (kw == '中午' && hour < 11) return hour + 12;
  if ((kw == '上午' || kw == '早上' || kw == '凌晨') && hour == 12) return 0;
  return hour;
}

int _minuteFromToken(String? token) {
  if (token == null || token.isEmpty) return 0;
  if (token == '半') return 30;
  return int.tryParse(token) ?? 0;
}

/// 在文本中查找日期，返回 (日期, 需要从标题中剔除的区间)。
(DateTime?, List<(int, int)>) _findDate(String text, DateTime base) {
  final spans = <(int, int)>[];

  var match = _reYmd.firstMatch(text);
  if (match != null) {
    final parsed = _safeDate(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
    if (parsed != null) return (parsed, [(match.start, match.end)]);
    return (null, spans);
  }

  // 相对日期：今天/明天/后天
  match = _reRelative.firstMatch(text);
  if (match != null) {
    const offsets = {
      '今天': 0,
      '今日': 0,
      '今晚': 0,
      '明天': 1,
      '明日': 1,
      '明晚': 1,
      '后天': 2,
      '大后天': 3,
    };
    return (
      DateTime(base.year, base.month, base.day).add(Duration(days: offsets[match.group(1)]!)),
      [(match.start, match.end)]
    );
  }

  // 周几：本周/下周/上周，或裸"周一"（取未来最近一次）
  match = _reWeekday.firstMatch(text);
  if (match != null) {
    final qualifier = match.group(1);
    final target = _weekdayCn[match.group(2)!]!;
    final monday = DateTime(base.year, base.month, base.day)
        .subtract(Duration(days: base.weekday - 1));
    var shifted = monday;
    if (qualifier == '下') {
      shifted = monday.add(const Duration(days: 7));
    } else if (qualifier == '上') {
      shifted = monday.subtract(const Duration(days: 7));
    }
    var candidate = shifted.add(Duration(days: target));
    if (qualifier == null && candidate.isBefore(DateTime(base.year, base.month, base.day))) {
      // "周一"出现在周日之后，通常指下一周
      candidate = candidate.add(const Duration(days: 7));
    }
    return (candidate, [(match.start, match.end)]);
  }

  match = _reMd.firstMatch(text);
  if (match != null) {
    var parsed = _safeDate(base.year, int.parse(match.group(1)!), int.parse(match.group(2)!));
    if (parsed != null) {
      // "10月20日19:00"：正则为了避开数字会漏掉"日"，这里补回区间末尾
      var end = match.end;
      if (end < text.length && (text[end] == '日' || text[end] == '号')) {
        end += 1;
      }
      // 跨年：如果日期比基准早很多（> 180 天），认为指下一年
      if (parsed.isBefore(base.subtract(const Duration(days: 180)))) {
        parsed = _safeDate(base.year + 1, int.parse(match.group(1)!), int.parse(match.group(2)!)) ??
            parsed;
      }
      return (parsed, [(match.start, end)]);
    }
  }

  match = _reMdDash.firstMatch(text);
  if (match != null) {
    final parsed = _safeDate(base.year, int.parse(match.group(1)!), int.parse(match.group(2)!));
    if (parsed != null) return (parsed, [(match.start, match.end)]);
  }

  return (null, spans);
}

((int, int), (int, int))? _periodBounds(int first, int last) {
  /// 把"第几节"映射成具体时刻，返回 ((起始时,分), (结束时,分))。
  if (first < 1 || last < 1 || first > _periodTimes.length || last > _periodTimes.length || first > last) {
    return null;
  }
  return (_periodTimes[first - 1], _periodEndTimes[last - 1]);
}

/// 解析时间区间或单个时刻；找不到返回 null。
ParsedTime? _findTimeRange(String text, DateTime? day, DateTime base) {
  final targetDay = day ?? base;
  final result = ParsedTime(day: day, hasAnchor: true);

  var match = _reRangeHhmm.firstMatch(text);
  if (match != null) {
    final sh = int.parse(match.group(1)!);
    final sm = int.parse(match.group(2)!);
    final eh = int.parse(match.group(3)!);
    final em = int.parse(match.group(4)!);
    if (sh <= 23 && eh <= 23) {
      result.start = DateTime(targetDay.year, targetDay.month, targetDay.day, sh, sm);
      result.end = DateTime(targetDay.year, targetDay.month, targetDay.day, eh, em);
      result.spans.add((match.start, match.end));
      return _finalizeRange(result);
    }
  }

  match = _reRangeHour.firstMatch(text);
  if (match != null) {
    final startHour = _coerceHour(match.group(1), int.parse(match.group(2)!));
    final startMinute = _minuteFromToken(match.group(3));
    final endHour = _coerceHour(match.group(4), int.parse(match.group(5)!));
    final endMinute = _minuteFromToken(match.group(6));
    if (startHour <= 23 && endHour <= 23) {
      result.start = DateTime(targetDay.year, targetDay.month, targetDay.day, startHour, startMinute);
      result.end = DateTime(targetDay.year, targetDay.month, targetDay.day, endHour, endMinute);
      result.spans.add((match.start, match.end));
      return _finalizeRange(result);
    }
  }

  // 节次区间优先于单个时刻（"3-4节"信息量更足）
  match = _rePeriodRange.firstMatch(text);
  if (match != null) {
    final first = int.parse(match.group(1)!);
    final last = int.parse(match.group(2)!);
    final bounds = _periodBounds(first, last);
    if (bounds != null) {
      final (bsH, bsM) = bounds.$1;
      final (beH, beM) = bounds.$2;
      result.start = DateTime(targetDay.year, targetDay.month, targetDay.day, bsH, bsM);
      result.end = DateTime(targetDay.year, targetDay.month, targetDay.day, beH, beM);
      result.spans.add((match.start, match.end));
      return result;
    }
  }

  match = _rePeriodSingle.firstMatch(text);
  if (match != null) {
    final period = int.parse(match.group(1)!);
    final bounds = _periodBounds(period, period);
    if (bounds != null) {
      final (bsH, bsM) = bounds.$1;
      final (beH, beM) = bounds.$2;
      result.start = DateTime(targetDay.year, targetDay.month, targetDay.day, bsH, bsM);
      result.end = DateTime(targetDay.year, targetDay.month, targetDay.day, beH, beM);
      result.spans.add((match.start, match.end));
      return result;
    }
  }

  match = _reSingleHhmm.firstMatch(text);
  if (match != null) {
    final hour = _coerceHour(match.group(1), int.parse(match.group(2)!));
    final minute = int.parse(match.group(3)!);
    if (hour <= 23 && minute <= 59) {
      result.start = DateTime(targetDay.year, targetDay.month, targetDay.day, hour, minute);
      result.spans.add((match.start, match.end));
      return result;
    }
  }

  match = _reSingleHour.firstMatch(text);
  if (match != null) {
    final hour = _coerceHour(match.group(1), int.parse(match.group(2)!));
    final minute = _minuteFromToken(match.group(3));
    if (hour <= 23) {
      result.start = DateTime(targetDay.year, targetDay.month, targetDay.day, hour, minute);
      result.spans.add((match.start, match.end));
      return result;
    }
  }

  if (day != null) {
    // 只有日期没有时刻：交给调用方按类型补默认时间
    result.hasAnchor = true;
    return result;
  }
  return null;
}

/// 跨零点（22:00-01:00）时把结束时间顺延到次日。
ParsedTime _finalizeRange(ParsedTime parsed) {
  if (parsed.start != null && parsed.end != null && !parsed.end!.isAfter(parsed.start!)) {
    parsed.end = parsed.end!.add(const Duration(days: 1));
  }
  return parsed;
}

// ---------------------------------------------------------------------- //
// 地点 / 类型 / 标题
// ---------------------------------------------------------------------- //

/// 查找地点：显式"地点：xxx" > 楼馆室提示词 > 房间号编码。
(String?, List<(int, int)>) _findLocation(String text) {
  var match = _reLocationLabel.firstMatch(text);
  if (match != null) {
    final value = match
        .group(1)!
        .trim();
    final trimmed = value.replaceAll(RegExp(r'^[，。;；]+|[，。;；]+$'), '');
    return (trimmed.isEmpty ? null : trimmed, [(match.start, match.end)]);
  }

  match = _reLocationHint.firstMatch(text);
  if (match != null) {
    // 去掉"在/于/到"等介词，避免地点里混入动词
    var candidate = match.group(1)!.trim().replaceAll(RegExp('^[在于去到]\\s*'), '');
    // 过滤把"教学楼"当标题词的误判：至少要带数字，或本身是明确的场地后缀
    if (RegExp(r'\d').hasMatch(candidate) ||
        RegExp('馆|厅|场|楼|室|中心|广场|食堂|宿舍|基地|公园').hasMatch(candidate)) {
      return (candidate, [(match.start, match.end)]);
    }
  }

  match = _reRoomCode.firstMatch(text);
  if (match != null) {
    return (match.group(1)!.replaceAll(' ', ''), [(match.start, match.end)]);
  }

  return (null, const []);
}

/// 按关键词猜测日程类型。
ScheduleType detectType(String text) {
  for (final (type, pattern) in _typeKeywords) {
    if (pattern.hasMatch(text)) return type;
  }
  return ScheduleType.task;
}

/// 剔除已识别的时间/地点片段，清掉编号与标签，得到标题。
String _cleanTitle(String text, List<(int, int)> spans) {
  var result = text;
  if (spans.isNotEmpty) {
    // 从后往前删，避免下标位移。
    // 注意：spans 可能是针对整段文本算的，而这里清的是标题行，
    // 区间可能超出本行长度——Python 切片越界是容忍的，这里同样夹紧而不是抛错。
    final sorted = [...spans]..sort((a, b) => b.$1.compareTo(a.$1));
    for (final (start, end) in sorted) {
      final s = start < result.length ? start : result.length;
      final e = end < result.length ? end : result.length;
      result = '${result.substring(0, s)} ${result.substring(e)}';
    }
  }
  var title = _reLeadingIndex.firstMatch(result.trim()) != null
      ? result.trim().replaceFirst(_reLeadingIndex, '')
      : result.trim();
  title = title.replaceAll(_reLabelBracket, ' ');
  title = title.replaceFirst(_reLeadingLabel, '');
  title = title.replaceFirst(_reLeadingBareLabel, '');
  title = title.replaceAll(_reSeparators, ' ');
  // 剔除被时间/地点占位后残留的孤立介词与连接词
  title = title.replaceAllMapped(RegExp(r'(?<!\S)(?:在|于|到|的)(?!\S)'), (_) => ' ');
  title = title.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  title = _stripEdge(title);
  // "10月20日19:00" 这类写法在删掉日期后可能残留一个"日/号"
  title = title.replaceFirst(RegExp(r'^[日月号]\s*'), '');
  // 删掉日期后残留的"（周六）"
  title = title.replaceAll(_reWeekdayBracket, ' ');
  // 只剩"兹定于""将于"这类引导词时清掉
  title = title.replaceFirst(RegExp(r'^(?:兹定于|定于|将于|谨定于|拟定于|拟于|计划于)\s*'), '');
  // 整体被括号/引号包住的名字去掉外壳（【迎新晚会】→ 迎新晚会）
  final wrapped = _reWrapBracket.firstMatch(title);
  if (wrapped != null && wrapped.group(1)!.trim().isNotEmpty) {
    title = wrapped.group(1)!.trim();
  }
  // 标题结尾的"通知/公告"是文种不是名字
  for (final suffix in const ['通知', '公告']) {
    if (title.endsWith(suffix) && title.length - suffix.length >= 4) {
      title = title.substring(0, title.length - suffix.length);
    }
  }
  title = title.replaceAll(RegExp(r'\s{2,}'), ' ');
  return _stripEdge(title);
}

/// 去掉两端用于展示的装饰字符（Python 版 `strip(" -—–·:：")` 的等价实现）。
String _stripEdge(String text) {
  const edge = {' ', '-', '—', '–', '·', ':', '：'};
  var start = 0;
  var end = text.length;
  while (start < end && edge.contains(text[start])) {
    start += 1;
  }
  while (end > start && edge.contains(text[end - 1])) {
    end -= 1;
  }
  return text.substring(start, end);
}

/// 判断一行是否包含时间锚点（用于决定按行拆分还是整段合并）。
bool _hasTimeWord(String text) {
  return _reYmd.hasMatch(text) ||
      _reMd.hasMatch(text) ||
      _reMdDash.hasMatch(text) ||
      _reRelative.hasMatch(text) ||
      _reWeekday.hasMatch(text) ||
      _reRangeHhmm.hasMatch(text) ||
      _reRangeHour.hasMatch(text) ||
      _reSingleHhmm.hasMatch(text) ||
      _reSingleHour.hasMatch(text) ||
      _rePeriodRange.hasMatch(text) ||
      _rePeriodSingle.hasMatch(text);
}

/// 只针对单行计算时间/地点区间再清标题（用于标题来源不是主行的情况）。
String _cleanLineTitle(String line, DateTime base) {
  final (day, dateSpans) = _findDate(line, base);
  final parsed = _findTimeRange(line, day, base);
  final spans = [...dateSpans];
  if (parsed != null) spans.addAll(parsed.spans);
  final (_, locationSpans) = _findLocation(line);
  spans.addAll(locationSpans);
  return _cleanTitle(line, spans);
}

/// 挑一行当标题来源。
///
/// 多行通知最常见的长这样：主行只有"时间：10月20日 19:00"，名字在另一行
/// "名称：迎新晚会"。直接用主行会把标题取成"时间"，所以先找显式的名字行，
/// 再找像标题的整句（以"通知/公告"结尾），最后看主行是不是纯属性行。
String _pickTitleSource(String mainLine, List<String> extraLines) {
  for (final line in extraLines) {
    if (_reNameLine.hasMatch(line)) return line;
  }
  // 段内自带标题行："12·5国际志愿者日主题活动通知"
  for (final line in [mainLine, ...extraLines]) {
    if (_reHeadlineTail.hasMatch(line) && line.trim().length >= 6 && !_hasTimeWord(line)) {
      return line;
    }
  }
  if (_reAttrLine.hasMatch(mainLine)) {
    for (final line in extraLines) {
      if (!_reAttrLine.hasMatch(line) && !_reNameLine.hasMatch(line)) {
        if (line.trim().length > 1 && !_hasTimeWord(line)) return line;
      }
    }
  }
  return mainLine;
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _isoMinutes(DateTime value) =>
    '${value.year}-${_twoDigits(value.month)}-${_twoDigits(value.day)} '
    '${_twoDigits(value.hour)}:${_twoDigits(value.minute)}';

/// 把一行主文本 + 若干补充行组装成一条草稿。
(ScheduleDraft?, List<String>) _buildEvent(
  String mainLine,
  List<String> extraLines,
  DateTime base, {
  String? titleHint,
}) {
  final warnings = <String>[];
  final combined = [mainLine, ...extraLines].join(' ');

  var (day, dateSpans) = _findDate(mainLine, base);
  var parsed = _findTimeRange(mainLine, day, base);
  if (parsed == null && extraLines.isNotEmpty) {
    // 时间写在下一行的情况："作业3\n截止 11月20日 23:59"
    (day, dateSpans) = _findDate(combined, base);
    parsed = _findTimeRange(combined, day, base);
  }

  if (parsed == null) return (null, warnings);

  final scheduleType = detectType(combined);
  final isDeadline = _reDeadline.hasMatch(combined);
  final spans = [...parsed.spans, ...dateSpans];

  final (location, locationSpans) = _findLocation(combined);
  spans.addAll(locationSpans);

  // ---------- 标题 ----------
  final titleSource = titleHint ?? _pickTitleSource(mainLine, extraLines);
  var title = titleSource == mainLine
      ? _cleanTitle(titleSource, spans)
      : _cleanLineTitle(titleSource, base);
  if (title.isEmpty) title = _cleanTitle(combined, spans);
  if (title.isEmpty) {
    final label = scheduleType.label;
    title = '$label（待补充标题）';
    warnings.add('有一处日程未能识别出标题，已使用类型占位，请手动修改');
  }

  // ---------- 时间 ----------
  final startValue = parsed.start;
  final endValue = parsed.end;
  DateTime startTime;
  DateTime endTime;

  if (startValue == null && endValue == null) {
    // 只有日期：按类型给默认时间段
    final targetDay = parsed.day ?? base;
    startTime = DateTime(targetDay.year, targetDay.month, targetDay.day, 9, 0);
    endTime = startTime.add(Duration(minutes: defaultDurationOf(scheduleType)));
    warnings.add('「$title」只识别到日期，时间按 09:00 填充，请核对');
  } else if (startValue == null) {
    startTime = endValue!.subtract(Duration(minutes: defaultDurationOf(scheduleType)));
    endTime = endValue;
  } else if (endValue == null) {
    startTime = startValue;
    endTime = startValue.add(Duration(minutes: defaultDurationOf(scheduleType)));
  } else {
    startTime = startValue;
    endTime = endValue;
  }

  if (isDeadline) {
    // 截止类事务：把"截止时刻"作为结束时间，向前取 30 分钟作为提醒窗口
    final deadline = parsed.end ?? startTime;
    endTime = deadline;
    startTime = deadline.subtract(const Duration(minutes: 30));
    if (!title.startsWith('截止')) title = '截止：$title';
  }

  if (!endTime.isAfter(startTime)) {
    endTime = startTime.add(Duration(minutes: defaultDurationOf(scheduleType)));
  }

  final notesParts = <String>[];
  if (extraLines.isNotEmpty) {
    // 已经当标题用的那一行不再重复塞进备注；
    // 小节标题（"一、活动基本信息"）和属性行（"地点：…"）也不是备注
    notesParts.addAll(
      extraLines.where((line) =>
          line != titleSource &&
          !_reSectionHead.hasMatch(line.trim()) &&
          !_reAttrLine.hasMatch(line.trim())),
    );
  }
  if (isDeadline && parsed.end != null) {
    notesParts.add('截止时间：${_isoMinutes(parsed.end!)}');
  }
  final notes = notesParts.map((part) => part.trim()).where((part) => part.isNotEmpty).join('；');
  final trimmedNotes = notes.isEmpty ? null : (notes.length > 500 ? notes.substring(0, 500) : notes);

  if (_reWeekly.hasMatch(combined)) {
    warnings.add('「$title」是每周重复的课程，本次只生成了最近一次，可在日历中复制');
  }

  final draft = ScheduleDraft(
    title: title.length > 200 ? title.substring(0, 200) : title,
    type: scheduleType,
    startTime: startTime,
    endTime: endTime,
    location: location,
    notes: trimmedNotes,
    remindEnabled: true,
    remindMinutes: defaultRemindOf(scheduleType),
    extractedBy: 'heuristic',
    sourceSnippet: combined.length > 500 ? combined.substring(0, 500) : combined,
  );
  return (draft, warnings);
}

/// 规则提取入口：返回 (草稿列表, 提示信息)。
(List<ScheduleDraft>, List<String>) extractWithRules(
  String rawText, {
  DateTime? baseDate,
  int maxItems = 100,
}) {
  final base = baseDate != null
      ? DateTime(baseDate.year, baseDate.month, baseDate.day)
      : DateTime.now();
  final baseDay = DateTime(base.year, base.month, base.day);
  final warnings = <String>[];
  final drafts = <ScheduleDraft>[];

  // 0) 先把 emoji 和复制时混进来的乱码字母清掉：
  //    "🕑活动时间：…" 去掉图标后才是可识别的"活动时间：…"
  final text = rawText.replaceAll(_reDecoration, '').replaceAll('\uFE0F', '');
  // 文档第一行往往就是标题，留给"块内找不到名字"的情况兜底
  String docHeadline = '';
  for (final line in text.split('\n')) {
    if (line.trim().isNotEmpty) {
      docHeadline = line.trim();
      break;
    }
  }

  // 1) 按空行切分逻辑段落；单行文本也能正常处理
  final blocks = text.split(RegExp(r'\n\s*\n')).where((block) => block.trim().isNotEmpty).toList();
  if (blocks.isEmpty) return (const [], ['未能识别到任何有效文本']);
  final skippedNoTime = <String>[];

  for (final block in blocks) {
    final lines = block.split('\n').map((line) => line.trim()).where((line) => line.isNotEmpty).toList();
    if (lines.isEmpty) continue;

    final anchored = lines.where(_hasTimeWord).toList();

    if (anchored.length >= 2) {
      // 一段里有多行都带时间：按行拆成多条（典型课程表 / 待办清单）
      for (var index = 0; index < lines.length; index++) {
        if (!_hasTimeWord(lines[index])) continue;
        final extra = <String>[];
        // 把紧随其后、不带时间的行作为该条的备注
        for (final follower in lines.sublist(index + 1)) {
          if (_hasTimeWord(follower)) break;
          extra.add(follower);
        }
        final (draft, warns) = _buildEvent(lines[index], extra, baseDay);
        warnings.addAll(warns);
        if (draft != null) drafts.add(draft);
      }
      continue;
    }

    // 只有一个时间锚点（或没有）：整段视为一条
    var mainIndex = 0;
    if (anchored.isNotEmpty) mainIndex = lines.indexOf(anchored.first);
    final mainLine = lines[mainIndex];
    final extraLines = [
      for (var idx = 0; idx < lines.length; idx++)
        if (idx != mainIndex) lines[idx],
    ];

    // 名字不在本段里：主行只是"活动时间：…"这类属性行时，
    // 退回用整篇文档的第一行当标题
    String? hint;
    if (_reAttrLine.hasMatch(mainLine) && !lines.any(_reNameLine.hasMatch)) {
      if (docHeadline.isNotEmpty && docHeadline != mainLine && !_reAttrLine.hasMatch(docHeadline)) {
        hint = docHeadline;
      }
    }

    final (draft, warns) = _buildEvent(mainLine, extraLines, baseDay, titleHint: hint);
    warnings.addAll(warns);
    if (draft != null) {
      drafts.add(draft);
    } else if (anchored.isEmpty && !_reSectionHead.hasMatch(mainLine.trim())) {
      // 整篇只有一行且没有时间时，这行就是唯一线索，必须报出来
      if (blocks.length == 1 || mainLine.trim() != docHeadline) {
        skippedNoTime.add(mainLine.length > 30 ? mainLine.substring(0, 30) : mainLine);
      }
    }
  }

  // 去重（标题 + 开始时间相同视为同一条）
  final seen = <String>{};
  final unique = <ScheduleDraft>[];
  for (final draft in drafts) {
    final key = '${draft.title}|${_isoMinutes(draft.startTime)}';
    if (seen.contains(key)) continue;
    seen.add(key);
    unique.add(draft);
  }

  if (skippedNoTime.isNotEmpty && unique.isEmpty) {
    warnings.add('「${skippedNoTime.first}」未识别到日期或时间，已跳过（可手动添加）');
  } else if (unique.isEmpty && warnings.isEmpty) {
    warnings.add('未能从文本中识别出日程，请检查是否包含日期/时间信息');
  } else if (skippedNoTime.isNotEmpty && unique.isNotEmpty) {
    warnings.add(
      '另有 ${skippedNoTime.length} 段文字没有日期/时间，已跳过（如「${skippedNoTime.first}…」）',
    );
  }

  return (unique.length > maxItems ? unique.sublist(0, maxItems) : unique, warnings);
}
