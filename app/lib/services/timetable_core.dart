/// 课表 PDF 解析的核心逻辑——移植自后端 `backend/app/services/timetable.py`。
///
/// 为什么不能直接把整页文本丢给规则引擎：
///     教务系统导出的课表是"7 列 × 若干节次行"的网格，一门课属于星期几
///     完全由**绘制坐标**决定。按内容流顺序输出文字时列信息会彻底丢失。
///
/// 做法：
///     1. PDF 层提供每个文本片段的 (y, x, text)；
///     2. 用表头「星期一…星期日」的 x 坐标算出列区间；
///     3. 把每列的文字按 y 从上到下拼成一段文本（跨页续排也能接上）；
///     4. 用 `(3-4节)…学分:x.x` 这种固定结构切出一门门课程。
///
/// 时间处理：课表里只有"节次"，没有钟点。按项目规则**不猜测**，
/// 未提供节次对照表（periodMap）时一律输出 start/end = null 并标记待确认。
library;

import 'weeks.dart';

const Map<int, String> kWeekdayLabels = {
  1: '星期一',
  2: '星期二',
  3: '星期三',
  4: '星期四',
  5: '星期五',
  6: '星期六',
  7: '星期日',
};

/// 不同教务系统对星期的写法不一，统一收敛成 1..7
final Map<String, int> _labelToWeekday = () {
  final map = <String, int>{};
  for (final entry in kWeekdayLabels.entries) {
    map[entry.value] = entry.key;
    map[entry.value.replaceFirst('星期', '周')] = entry.key;
    map[entry.value.replaceFirst('星期', '礼拜')] = entry.key;
  }
  map['周天'] = 7;
  map['星期天'] = 7;
  map['星期日'] = 7;
  return map;
}();

/// 表格左侧的固定标签，不参与正文
const Set<String> _leftLabels = {'时间段', '节次', '上午', '下午', '晚上', '中午'};

/// 教务系统对"还没排教室"的占位写法，按缺省处理
const Set<String> _unplacedLocations = {'未排地点', '未安排', '待定'};

/// "(3-4节)" —— 一门课详情的起点；兼容"第3-4节"、全角括号、波浪线分隔
final RegExp _periodMarker = RegExp(r'[(（]\s*第?\s*(\d{1,2})\s*[-~－—]\s*(\d{1,2})\s*节?\s*[)）]');

/// 详情以 "学分:2.0" 收尾，其后紧跟下一门课的名字
final RegExp _creditEnd = RegExp(r'学分\s*[:：]\s*\d+(?:\.\d+)?');

/// 周次文本
final RegExp _weeksRe = RegExp(r'(\d+(?:\s*[-,]\s*\d+)*)\s*周\s*(?:[\(（]\s*([单双])\s*[\)）])?');

/// 字段名各校写法不同，用同义词组覆盖（分隔符全角/半角都接受）
final Map<String, RegExp> _fieldRe = {
  'campus': RegExp(r'校区\s*[:：]\s*([^/]*)'),
  'location': RegExp(r'(?:场地|地点|教室|上课地点)\s*[:：]\s*([^/]*)'),
  'teacher': RegExp(r'(?:教师|老师|任课教师|授课教师)\s*[:：]\s*([^/]*)'),
  'teaching_class': RegExp(r'教学班\s*[:：]\s*([^/]*)'),
  'class_members': RegExp(r'教学班组成\s*[:：]\s*([^/]*)'),
  'assessment': RegExp(r'考核方式\s*[:：]\s*([^/]*)'),
};

/// 课程名里常见的装饰符
final RegExp _nameNoise = RegExp(r'[★☆◆■□●○▲△※\s]+');

/// PDF 层提供的一个文本片段（坐标为 PDF 页面坐标，y 向上为正）。
class PdfFragment {
  const PdfFragment({required this.y, required this.x, required this.text});

  final double y;
  final double x;
  final String text;
}

/// 解析出的一门课（字段与"字段清单"一一对应）。
class TimetableRow {
  TimetableRow({
    required this.title,
    this.weekday,
    this.periodStart,
    this.periodEnd,
    this.weeksText = '',
    this.weekStart,
    this.weekEnd,
    this.weekParity = 'all',
    this.location,
    this.campus,
    this.teacher,
    this.teachingClass,
    this.startTime,
    this.endTime,
  });

  String title;
  int? weekday;
  int? periodStart;
  int? periodEnd;
  String weeksText;
  int? weekStart;
  int? weekEnd;
  String weekParity;
  String? location;
  String? campus;
  String? teacher;
  String? teachingClass;
  String? startTime;
  String? endTime;
  final List<String> pending = [];

  String get weekdayLabel => kWeekdayLabels[weekday ?? 0] ?? '【待确认】';

  String get periodLabel {
    if (periodStart == null || periodEnd == null) return '【待确认】';
    if (periodStart == periodEnd) return '第$periodStart节';
    return '第$periodStart-$periodEnd节';
  }

  Object dedupeKey() => (
        title,
        weekday,
        periodStart,
        periodEnd,
        weeksText,
        teacher,
        location,
      );
}

/// 一次课表解析的完整结果（供前端渲染"核对表格"，确认后再导入）。
class TimetableParse {
  final List<TimetableRow> rows = [];
  final List<String> warnings = [];
  final List<String> notes = [];
  int pageCount = 0;
  int fragmentCount = 0;

  bool get needsConfirm => true;
}

String _cleanName(String raw) {
  var text = raw.trim();
  // 去掉上一门课的残留分隔符
  while (text.startsWith('/')) {
    text = text.substring(1).trim();
  }
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1).trim();
  }
  return text.replaceAll(_nameNoise, '').trim();
}

/// 从一门课详情的正文里切出"到学分结束"的部分，返回 (详情, 消费字符数)。
(String, int) _cutDetail(String body) {
  final match = _creditEnd.firstMatch(body);
  if (match == null) return (body, body.length);
  return (body.substring(0, match.end), match.end);
}

/// 把 '/校区:…/场地:…/教师:…' 这类平铺字段填进 [row]。
void _parseDetail(String detail, TimetableRow row) {
  _fieldRe.forEach((name, pattern) {
    final match = pattern.firstMatch(detail);
    if (match != null) {
      final value = match.group(1)!.trim();
      if (value.isNotEmpty) {
        switch (name) {
          case 'campus':
            row.campus = value;
          case 'location':
            row.location = value;
          case 'teacher':
            row.teacher = value;
          case 'teaching_class':
            row.teachingClass = value;
          case 'class_members':
          case 'assessment':
            break;
        }
      }
    }
  });

  final match = _weeksRe.firstMatch(detail);
  if (match != null) {
    final spec = parseWeeks(match.group(0));
    row.weeksText = spec.text;
    row.weekStart = spec.start;
    row.weekEnd = spec.end;
    row.weekParity = spec.parity;
  }
}

/// 一门切出来的课：(课程名, 起始节, 结束节, 详情)。
typedef CourseSlice = (String name, int periodStart, int periodEnd, String detail);

/// 把一列的文字切成 [(课程名, 起始节, 结束节, 详情), …]。
///
/// 依赖教务系统的固定结构：`课程名 (x-y节)周次/校区:…/学分:x.x`，
/// 一门课详情以 `学分:x.x` 收尾，紧接着是下一门课的名字。
List<CourseSlice> splitCourses(String columnText) {
  final markers = _periodMarker.allMatches(columnText).toList();
  if (markers.isEmpty) return const [];

  final results = <CourseSlice>[];
  var cursor = 0;
  for (var index = 0; index < markers.length; index++) {
    final marker = markers[index];
    final name = _cleanName(columnText.substring(cursor, marker.start));
    final bodyEnd = index + 1 < markers.length ? markers[index + 1].start : columnText.length;
    final (detail, consumed) = _cutDetail(columnText.substring(marker.end, bodyEnd));
    cursor = marker.end + consumed;
    if (name.isNotEmpty) {
      results.add((name, int.parse(marker.group(1)!), int.parse(marker.group(2)!), detail));
    }
  }
  return results;
}

/// 解析"其他课程：形势与政策(3)★崔德华(共4周)/6-9周/…"这类无星期信息的内容。
///
/// 这类条目标不出星期与节次，按规则全部标为待确认，等人工补充。
TimetableRow? parseFreeCourse(String text) {
  var body = text;
  for (final prefix in const ['其他课程：', '其他课程:']) {
    final position = body.indexOf(prefix);
    if (position >= 0) {
      body = body.substring(position + prefix.length);
      break;
    }
  }
  final title = body.split(RegExp(r'[★☆]')).first.trim();
  if (title.isEmpty) return null;

  final row = TimetableRow(title: title);
  final teacher = RegExp(r'[★☆]\s*([^/(（]+)').firstMatch(body);
  if (teacher != null) {
    row.teacher = teacher.group(1)!.trim();
  }

  // 优先匹配区间写法（"6-9周"），避免被"共4周"里的"4周"抢先命中
  final weeks = RegExp(r'(\d+\s*-\s*\d+)\s*周').firstMatch(body) ?? RegExp(r'(\d+)\s*周').firstMatch(body);
  if (weeks != null) {
    final spec = parseWeeks('${weeks.group(1)}周');
    row.weeksText = spec.text;
    row.weekStart = spec.start;
    row.weekEnd = spec.end;
    row.weekParity = spec.parity;
  }

  row.pending.addAll(['weekday', 'period', 'start_time', 'end_time']);
  if (row.weekStart == null) row.pending.add('weeks');
  if (row.location == null || row.location!.isEmpty) row.pending.add('location');
  if (row.teacher == null || row.teacher!.isEmpty) row.pending.add('teacher');
  return row;
}

/// 由表头中心点推出分界线的坐标。
List<double> columnBounds(List<double> centers) {
  if (centers.length < 2) return const [];
  final spacing = (centers.last - centers.first) / (centers.length - 1);
  final half = spacing / 2;
  return [centers.first - half, ...centers.map((center) => center + half)];
}

/// 返回 0..count-1 的列下标。
int columnOf(double x, List<double> bounds, int count) {
  for (var index = 0; index < count; index++) {
    if (bounds[index] <= x && x < bounds[index + 1]) return index;
  }
  return x >= bounds.last ? count - 1 : 0;
}

/// 表头「星期一…星期日」沿哪个方向排布：返回表头的 x 跨度与 y 跨度。
(double, double) _headerSpread(List<PdfFragment> headers) {
  var minX = headers.first.x, maxX = headers.first.x;
  var minY = headers.first.y, maxY = headers.first.y;
  for (final header in headers.skip(1)) {
    if (header.x < minX) minX = header.x;
    if (header.x > maxX) maxX = header.x;
    if (header.y < minY) minY = header.y;
    if (header.y > maxY) maxY = header.y;
  }
  return (maxX - minX, maxY - minY);
}

/// 轴归一化：把"表头沿纵向排布"的页面转成常规朝向。
///
/// 常规课表里表头沿 x 轴排开、同一行；但页面带 `/Rotate 90` 时，PDFium 返回的是
/// **应用旋转之后**的显示坐标——表头变成 x 相同、y 递增，星期列沿 y 轴分布。
/// 此时对调所有片段的 (x, y)，后续列聚类逻辑无需区分朝向。
///
/// 对调后的纵向还要定正负方向：正文（片段占多数的一侧）必须位于表头**下方**、
/// 页面标题位于表头上方，否则"从上到下拼接"与"剔除标题行"都会失效。
/// 因此按表头两侧的片段数量判定哪一侧是正文，正文一侧取较小的 y。
///
/// 未旋转的页面原样返回，行为不变。
List<List<PdfFragment>> normalizeAxes(List<List<PdfFragment>> pages) {
  List<PdfFragment>? headers;
  for (final fragments in pages) {
    final found = [
      for (final fragment in fragments)
        if (_labelToWeekday.containsKey(fragment.text)) fragment,
    ];
    if (found.length >= 2) {
      headers = found;
      break;
    }
  }
  if (headers == null) return pages;

  final (xSpread, ySpread) = _headerSpread(headers);
  if (ySpread <= xSpread) return pages; // 常规朝向

  var headerX = 0.0;
  for (final header in headers) {
    headerX += header.x;
  }
  headerX /= headers.length;

  var left = 0, right = 0;
  for (final fragments in pages) {
    for (final fragment in fragments) {
      if (_labelToWeekday.containsKey(fragment.text)) continue;
      if (fragment.x > headerX) {
        right++;
      } else {
        left++;
      }
    }
  }
  // 正文在右侧 → 右侧的 x 要变成较小的 y，即取负
  final flip = right > left;

  return [
    for (final fragments in pages)
      [
        for (final fragment in fragments)
          PdfFragment(x: fragment.y, y: flip ? -fragment.x : fragment.x, text: fragment.text),
      ],
  ];
}

/// 把 PDF 全部页面的片段解析成课表行。
///
/// [pages] 按页序给出每页的片段列表；坐标为 PDF 页面坐标（y 向上为正）。
/// 页面旋转导致的表头纵向排布会由 [normalizeAxes] 自动归一化。
/// [periodMap] 为"单个节次 → (开始, 结束)"的对照表；为空时时间标待确认。
TimetableParse parseTimetableFragments(
  List<List<PdfFragment>> rawPages,
  Map<int, (String, String)> periodMap,
) {
  final pages = normalizeAxes(rawPages);
  final parse = TimetableParse()..pageCount = pages.length;

  List<double>? centers;
  List<int>? headerWeekdays;
  final pageData = <(List<PdfFragment>, double?)>[];

  for (final fragments in pages) {
    parse.fragmentCount += fragments.length;
    final headers = [
      for (final fragment in fragments)
        if (_labelToWeekday.containsKey(fragment.text)) fragment,
    ];
    double? pageHeaderY;
    if (headers.length >= 2 && centers == null) {
      headers.sort((a, b) => a.x.compareTo(b.x));
      centers = headers.map((header) => header.x).toList();
      headerWeekdays = headers.map((header) => _labelToWeekday[header.text]!).toList();
      pageHeaderY = headers.map((header) => header.y).reduce((a, b) => a > b ? a : b);
    }
    pageData.add((fragments, pageHeaderY));
  }

  if (centers == null) {
    parse.warnings.add('未找到「星期一…星期日」表头，无法确定星期列，请检查 PDF 版式');
    return parse;
  }

  final bounds = columnBounds(centers);
  final columnCount = centers.length;

  // 每一列的文字按页序 + y 从上到下拼接（跨页续排的课程也能接上）
  final columnTexts = List.generate(columnCount, (_) => <String>[]);
  final leftParts = <String>[];
  for (final (fragments, pageHeader) in pageData) {
    final sorted = [...fragments]..sort((a, b) {
        final by = b.y.compareTo(a.y);
        if (by != 0) return by;
        return a.x.compareTo(b.x);
      });
    for (final fragment in sorted) {
      if (_labelToWeekday.containsKey(fragment.text) || _leftLabels.contains(fragment.text)) {
        continue;
      }
      if (pageHeader != null && fragment.y > pageHeader - 1) {
        continue; // 标题行（学年、学号、姓名）
      }
      if (fragment.x < bounds.first) {
        // 左侧说明区（"其他课程：…"）没有星期信息，单独收集后解析
        if (fragment.text.length > 3 && !RegExp(r'^\d+$').hasMatch(fragment.text)) {
          leftParts.add(fragment.text);
        }
        continue;
      }
      columnTexts[columnOf(fragment.x, bounds, columnCount)].add(fragment.text);
    }
  }

  if (leftParts.isNotEmpty) {
    parse.notes.add(leftParts.join());
    leftParts.clear();
  }

  final seen = <Object>{};
  for (var index = 0; index < columnTexts.length; index++) {
    // 星期以表头文字为准，而不是"从左数第几列"
    final weekday = headerWeekdays?[index] ?? index + 1;
    final joined = columnTexts[index].join();
    for (final (name, periodStart, periodEnd, detail) in splitCourses(joined)) {
      final row = TimetableRow(
        title: name,
        weekday: weekday,
        periodStart: periodStart,
        periodEnd: periodEnd,
      );
      _parseDetail(detail, row);

      if (periodMap.isNotEmpty) {
        final start = periodMap[row.periodStart ?? -1];
        final end = periodMap[row.periodEnd ?? -1];
        if (start != null && end != null) {
          row.startTime = start.$1;
          row.endTime = end.$2;
        }
      }

      // 缺什么就标什么，绝不脑补
      if (row.periodStart == null || row.periodEnd == null) row.pending.add('period');
      if (row.weekStart == null) row.pending.add('weeks');
      if (row.startTime == null) row.pending.add('start_time');
      if (row.endTime == null) row.pending.add('end_time');
      if (row.location == null || row.location!.isEmpty || _unplacedLocations.contains(row.location)) {
        row.pending.add('location');
      }
      if (row.teacher == null || row.teacher!.isEmpty) row.pending.add('teacher');

      final key = row.dedupeKey();
      if (seen.contains(key)) continue;
      seen.add(key);
      parse.rows.add(row);
    }
  }

  // "其他课程：xxx" 这类说明区内容没有星期/节次，单独成行并全部标待确认
  for (final note in parse.notes) {
    final row = parseFreeCourse(note);
    if (row != null && !seen.contains(row.dedupeKey())) {
      seen.add(row.dedupeKey());
      parse.rows.add(row);
    }
  }

  if (periodMap.isEmpty) {
    parse.warnings.add(
      '课表只标注了节次、没有钟点时间：开始/结束时间已标记为待确认。'
      '请在「设置 → 学期设置」里填写节次时间对照，再重新解析。',
    );
  }
  if (parse.notes.isNotEmpty) {
    parse.warnings.add('「其他课程」等说明区内容缺少星期/节次，已单独列出并标为待确认');
  }

  parse.rows.sort((a, b) {
    final byWeekday = (a.weekday ?? 9).compareTo(b.weekday ?? 9);
    if (byWeekday != 0) return byWeekday;
    final byPeriod = (a.periodStart ?? 99).compareTo(b.periodStart ?? 99);
    if (byPeriod != 0) return byPeriod;
    return a.title.compareTo(b.title);
  });
  return parse;
}
