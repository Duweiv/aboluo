import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/course_expansion.dart';
import '../services/local_settings_store.dart';
import '../services/period_placement.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 课程块色板（WakeUp 风格：实底柔和色 + 白字）。
const List<Color> courseBlockPalette = [
  Color(0xFF5B8FF9), // 蓝
  Color(0xFF9B7BF5), // 紫
  Color(0xFF3ABBA0), // 青
  Color(0xFFF2778F), // 玫红
  Color(0xFFFF9F55), // 橙
  Color(0xFF61C06D), // 绿
  Color(0xFF6472E8), // 靛
  Color(0xFF54AEE4), // 浅蓝
];

/// 按课名取块颜色：同一门课（同名）全学期同色。
///
/// 用自算哈希而不是 `String.hashCode`：后者不保证跨进程稳定，
/// 重启后颜色会跳变。规范化（去装饰符/空白）后哈希，
/// 「操作系统★」和「操作系统」同色。
Color courseBlockColor(String rawTitle) {
  var normalized = stripTitleDecorations(rawTitle);
  if (normalized.isEmpty) normalized = rawTitle;
  var hash = 0;
  for (final rune in normalized.runes) {
    hash = (hash * 31 + rune) & 0x7FFFFFFF;
  }
  return courseBlockPalette[hash % courseBlockPalette.length];
}

/// 去掉标题里的装饰符（★☆ 等）与空白，只留正文。
String stripTitleDecorations(String raw) {
  const decorations = '★☆✦✧✩✪✫✬✭✮✯✰※◆◇●○■□▲△▼▽►▸◄◂▪▫•·＊*';
  var title = raw;
  for (final rune in decorations.runes) {
    title = title.replaceAll(String.fromCharCode(rune), '');
  }
  return title.replaceAll(RegExp(r'\s+'), '');
}

/// 课表左上角标题信息：周次文本（如「第 14 周 周六」）+ 日期文本（固定今天）。
class WeekHeaderInfo {
  const WeekHeaderInfo({required this.weekText, required this.dateText});

  final String weekText;
  final String dateText;
}

/// WakeUp 式周课表：固定节次行、课程块跨节次、左右滑动按周切换。
///
/// 行模型见 `services/period_placement.dart`；配色按课名（[courseBlockColor]）。
/// 组件整体是一个固定高度的盒子（放进外层滚动列表），横向翻页由
/// [PageView] 承担，初始页对应"本周所在周"。
///
/// 数据源是两类：真实日程（[schedules]，按日期筛选）与课程实体
/// （[courses]，按周次筛选后虚拟展开成当天实例）。课程块点击走
/// [onEditCourse]，空格子点击走 [onEmptyCellTap]。
class WeekTimetable extends StatefulWidget {
  const WeekTimetable({
    super.key,
    required this.schedules,
    required this.onEdit,
    this.courses = const <Course>[],
    this.selectionMode = false,
    this.selectedIds = const <int>{},
    this.onToggleSelect,
    this.onHeaderChanged,
    this.onEmptyCellTap,
    this.onEditCourse,
  });

  final List<Schedule> schedules;

  /// 课程实体（按所看周的周次筛选后渲染）
  final List<Course> courses;

  /// 非多选模式下点击课程块的回调
  final ValueChanged<Schedule> onEdit;

  /// 点击课程块上的课程实体时回调（id 为负的虚拟日程）
  final ValueChanged<Course>? onEditCourse;

  /// 多选模式：点击课程块切换选中，而不是打开编辑
  final bool selectionMode;

  final Set<int> selectedIds;

  final ValueChanged<Schedule>? onToggleSelect;

  /// 左上角标题（周次 + 今天日期）变化时回调，翻页/初始化后触发
  final ValueChanged<WeekHeaderInfo>? onHeaderChanged;

  /// 点击空白节次格子回调（该格所在日期 + 节次号）；多选模式下不触发
  final void Function(DateTime day, int period)? onEmptyCellTap;

  /// 同一位置重叠的课达到这个数时折叠成「N 门课」。
  static const int collapseThreshold = 3;

  @override
  State<WeekTimetable> createState() => WeekTimetableState();
}

class WeekTimetableState extends State<WeekTimetable> {
  static const double rowHeight = 54;
  static const double rowGap = 3;
  static const double _timeColWidth = 38;
  static const int _initialPage = 500;

  late final PageController _pageController;
  int _currentPage = _initialPage;

  Map<int, (String, String)>? _periodMap;
  DateTime? _termStart;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _initialPage);
    _loadSettings();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final periodMap = await LocalSettingsStore.resolvePeriodMap();
    final termStart = await LocalSettingsStore.loadTermStart();
    if (!mounted) return;
    setState(() {
      _periodMap = periodMap;
      _termStart = termStart;
    });
    _emitHeader();
  }

  // ------------------------------------------------------------------ //
  // 周与页的换算
  // ------------------------------------------------------------------ //

  static DateTime _mondayOf(DateTime value) {
    final date = DateTime(value.year, value.month, value.day);
    return date.subtract(Duration(days: date.weekday - 1));
  }

  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// 页码对应的周一：初始页 = 本周所在周。
  DateTime _weekStartOf(int page) {
    final base = _mondayOf(_today());
    return base.add(Duration(days: 7 * (page - _initialPage)));
  }

  /// 点击左上角标题时由外部调用：回到本周
  void goToThisWeek() {
    if (_currentPage == _initialPage) return;
    _pageController.animateToPage(
      _initialPage,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  /// 页码对应周的周次号（1..30），未配置学期起点或越界时返回 null
  int? _weekNoOf(DateTime weekStart) {
    final term = _termStart;
    if (term == null) return null;
    final termMonday = _mondayOf(term);
    final diffDays = weekStart.difference(termMonday).inDays;
    if (diffDays >= 0 && diffDays % 7 == 0) {
      final weekNo = diffDays ~/ 7 + 1;
      if (weekNo >= 1 && weekNo <= 30) return weekNo;
    }
    return null;
  }

  /// 把当前页的周次 + 今天日期上报给外层（AppBar 左上角标题）。
  /// 日期固定显示今天；周次跟随所看周，非本周时追加「（非本周）」。
  void _emitHeader() {
    final onHeaderChanged = widget.onHeaderChanged;
    if (onHeaderChanged == null) return;
    final weekStart = _weekStartOf(_currentPage);
    final isThisWeek = _mondayOf(_today()) == weekStart;
    final today = _today();
    final weekNo = _weekNoOf(weekStart);
    final weekPart = weekNo != null
        ? '第 $weekNo 周${isThisWeek ? '' : '（非本周）'}'
        : (isThisWeek ? null : '非本周');
    onHeaderChanged(WeekHeaderInfo(
      weekText: [
        if (weekPart != null) weekPart,
        Formatters.weekday(today),
      ].join(' '),
      dateText: '${today.year}/${today.month}/${today.day}',
    ));
  }

  // ------------------------------------------------------------------ //
  // 布局
  // ------------------------------------------------------------------ //

  @override
  Widget build(BuildContext context) {
    final periodMap = _periodMap;
    if (periodMap == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 60),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    return Padding(
      // 左侧紧贴屏幕边缘，时间列不再留外边距
      padding: const EdgeInsets.fromLTRB(0, 8, 10, 0),
      child: SizedBox(
        height: _gridHeight(periodMap),
        child: PageView.builder(
          controller: _pageController,
          onPageChanged: (page) {
            // 翻周时收起加号块
            _activeAddCell = null;
            setState(() => _currentPage = page);
            _emitHeader();
          },
          itemBuilder: (context, page) =>
              _buildWeekPage(context, _weekStartOf(page), periodMap),
        ),
      ),
    );
  }

  double _gridHeight(Map<int, (String, String)> periodMap) {
    final rows = rowCountFor(periodMap, const []);
    // 表头(28) + 行数 × 行高 + 行间 gap
    return 28 + rows * rowHeight + (rows - 1) * rowGap;
  }

  // 多选状态与「点击空格子出加号」的状态都放在这里：
  // _activeAddCell 为当前显示加号块的 (日期, 节次)，全周最多一个
  (DateTime, int)? _activeAddCell;

  void _activateAddCell(DateTime day, int period) {
    setState(() => _activeAddCell = (day, period));
  }

  /// 点击加号块：清掉加号并打开「新建课程/日程」选择
  void _confirmAddCell(DateTime day, int period) {
    _activeAddCell = null;
    setState(() {});
    widget.onEmptyCellTap?.call(day, period);
  }

  /// 任何课程块交互都会收起加号块
  void _dismissAddCell() {
    if (_activeAddCell == null) return;
    _activeAddCell = null;
    setState(() {});
  }

  Widget _buildWeekPage(
    BuildContext context,
    DateTime weekStart,
    Map<int, (String, String)> periodMap,
  ) {
    final weekEnd = weekStart.add(const Duration(days: 7));
    final weekItems = widget.schedules
        .where((item) =>
            !item.startTime.isBefore(weekStart) && item.startTime.isBefore(weekEnd))
        .toList();

    // 课程实体：按所看周的周次筛选，虚拟展开成本周各天的上课实例
    final weekNo = _weekNoOf(weekStart);
    final weekCourses = weekNo == null
        ? const <Course>[]
        : widget.courses.where((c) => c.weeksSpec.weeks.contains(weekNo)).toList();
    final courseById = <int, Course>{
      for (final course in weekCourses) course.id: course,
    };
    for (var day = 0; day < 7; day++) {
      final date = weekStart.add(Duration(days: day));
      for (final course in weekCourses) {
        if (course.weekday != day + 1) continue;
        final occurrence =
            courseOccurrenceOn(course, date, _termStart, periodMap);
        if (occurrence != null) weekItems.add(occurrence);
      }
    }

    final placedDays = placeWeek(weekItems, periodMap);
    final rowCount = rowCountFor(periodMap, placedDays.expand((day) => day));
    final today = _today();

    return LayoutBuilder(
      builder: (context, constraints) {
        final dayWidth = (constraints.maxWidth - _timeColWidth) / 7;
        final rowsHeight = rowCount * rowHeight + (rowCount - 1) * rowGap;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // 左上角月份角格（WakeUp 式：月份贴在最左，与星期表头同行）
                SizedBox(
                  width: _timeColWidth,
                  height: 28,
                  child: _MonthCell(month: weekStart.month),
                ),
                for (var day = 0; day < 7; day++)
                  SizedBox(
                    width: dayWidth,
                    height: 28,
                    child: _HeaderCell(
                      date: weekStart.add(Duration(days: day)),
                      today: today,
                    ),
                  ),
              ],
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: _timeColWidth,
                  height: rowsHeight,
                  child: _TimeLabels(periodMap: periodMap, rowCount: rowCount),
                ),
                for (var day = 0; day < 7; day++)
                  SizedBox(
                    width: dayWidth,
                    child: _DayColumn(
                      width: dayWidth,
                      items: placedDays[day],
                      rowCount: rowCount,
                      isToday: weekStart.add(Duration(days: day)) == today,
                      date: weekStart.add(Duration(days: day)),
                      selectionMode: widget.selectionMode,
                      selectedIds: widget.selectedIds,
                      onToggleSelect: widget.onToggleSelect,
                      onEdit: (schedule) {
                        _dismissAddCell();
                        widget.onEdit(schedule);
                      },
                      onEditCourse: (course) {
                        _dismissAddCell();
                        widget.onEditCourse?.call(course);
                      },
                      courseById: courseById,
                      // WakeUp 式：先点出加号，再点加号打开添加选择
                      activeAddPeriod: widget.selectionMode ||
                              _activeAddCell == null ||
                              _activeAddCell!.$1 != weekStart.add(Duration(days: day))
                          ? null
                          : _activeAddCell!.$2,
                      onEmptyCellActivate: _activateAddCell,
                      onAddBlockTap: _confirmAddCell,
                      onShowAggregate: (items) {
                        _dismissAddCell();
                        _showAggregateDialog(items);
                      },
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  Future<void> _showAggregateDialog(List<Schedule> items) async {
    final sorted = [...items]..sort((a, b) => a.startTime.compareTo(b.startTime));
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          '${Formatters.weekday(sorted.first.startTime)} '
          '${Formatters.time(sorted.first.startTime)}-'
          '${Formatters.time(sorted.first.endTime)}',
        ),
        contentPadding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
        content: SizedBox(
          width: 340,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in sorted)
                  ListTile(
                    dense: true,
                    leading: Container(
                      width: 5,
                      height: 30,
                      decoration: BoxDecoration(
                        color: courseBlockColor(item.title),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    title: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      [
                        '${Formatters.time(item.startTime)}-${Formatters.time(item.endTime)}',
                        if (item.location != null && item.location!.isNotEmpty)
                          item.location!,
                      ].join(' · '),
                      style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                    ),
                    trailing: widget.selectionMode && item.id > 0
                        ? Icon(
                            widget.selectedIds.contains(item.id)
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            size: 18,
                            color: widget.selectedIds.contains(item.id)
                                ? AppTheme.primary
                                : const Color(0xFFC3C9D6),
                          )
                        : const Icon(Icons.edit_outlined,
                            size: 16, color: Color(0xFFC3C9D6)),
                    onTap: () {
                      if (widget.selectionMode && item.id > 0) {
                        widget.onToggleSelect?.call(item);
                      } else {
                        Navigator.of(dialogContext).pop();
                        if (item.id < 0) {
                          final course = widget.courses
                              .where((c) => c.id == -item.id)
                              .toList();
                          if (course.isNotEmpty) {
                            widget.onEditCourse?.call(course.first);
                          }
                        } else {
                          widget.onEdit(item);
                        }
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// 左侧时间列：每行「节次号 + 开始时刻」。
class _TimeLabels extends StatelessWidget {
  const _TimeLabels({required this.periodMap, required this.rowCount});

  final Map<int, (String, String)> periodMap;
  final int rowCount;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var period = 1; period <= rowCount; period++)
          SizedBox(
            height: WeekTimetableState.rowHeight +
                (period < rowCount ? WeekTimetableState.rowGap : 0),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$period',
                    style: const TextStyle(
                      fontSize: 10.5,
                      height: 1.1,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textMuted,
                    ),
                  ),
                  if (periodMap.containsKey(period)) ...[
                    Text(
                      periodMap[period]!.$1,
                      style: const TextStyle(
                        fontSize: 8,
                        height: 1.15,
                        color: Color(0xFF9AA3B5),
                      ),
                    ),
                    // WakeUp 式：每节同时标注结束时刻
                    Text(
                      periodMap[period]!.$2,
                      style: const TextStyle(
                        fontSize: 8,
                        height: 1.15,
                        color: Color(0xFF9AA3B5),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 一天的列：节次行底格（点击出加号块）+ 课程块（重叠时切列，≥3 门折叠）。
class _DayColumn extends StatelessWidget {
  const _DayColumn({
    required this.width,
    required this.items,
    required this.rowCount,
    required this.isToday,
    required this.date,
    required this.selectionMode,
    required this.selectedIds,
    required this.onToggleSelect,
    required this.onEdit,
    required this.courseById,
    required this.onShowAggregate,
    required this.onEmptyCellActivate,
    required this.onAddBlockTap,
    this.activeAddPeriod,
    this.onEditCourse,
  });

  /// 列宽（页内 LayoutBuilder 算好后传入）
  final double width;
  final List<PlacedCourse> items;
  final int rowCount;
  final bool isToday;
  final DateTime date;
  final bool selectionMode;
  final Set<int> selectedIds;
  final ValueChanged<Schedule>? onToggleSelect;
  final ValueChanged<Schedule> onEdit;

  /// 本页出现的课程实体（虚拟日程 id → 课程），用于把负 id 点击分流到课程编辑
  final Map<int, Course> courseById;
  final ValueChanged<Course>? onEditCourse;

  /// 当前显示加号块的节次（null = 本列没有加号块）
  final int? activeAddPeriod;

  /// 点击空白节次格子：在该格显示加号块
  final void Function(DateTime day, int period) onEmptyCellActivate;

  /// 点击加号块：打开「新建课程/日程」选择
  final void Function(DateTime day, int period) onAddBlockTap;
  final ValueChanged<List<Schedule>> onShowAggregate;

  double _topOf(int period) =>
      (period - 1) * (WeekTimetableState.rowHeight + WeekTimetableState.rowGap);

  double _heightOf(int span) =>
      span * WeekTimetableState.rowHeight + (span - 1) * WeekTimetableState.rowGap;

  /// 点击课程块：课程实体走 [onEditCourse]，多选模式下只切真实日程的选中态
  void _handleBlockTap(Schedule schedule) {
    if (schedule.id < 0) {
      if (!selectionMode) {
        final course = courseById[-schedule.id];
        if (course != null) onEditCourse?.call(course);
      }
      return;
    }
    if (selectionMode) {
      onToggleSelect?.call(schedule);
    } else {
      onEdit(schedule);
    }
  }

  @override
  Widget build(BuildContext context) {
    final columnHeight =
        rowCount * WeekTimetableState.rowHeight + (rowCount - 1) * WeekTimetableState.rowGap;
    return SizedBox(
      height: columnHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 节次行底格：点击空白处在该格显示加号块
          for (var period = 1; period <= rowCount; period++)
            Positioned(
              top: _topOf(period),
              left: 0,
              right: 0,
              height: WeekTimetableState.rowHeight,
              child: GestureDetector(
                // 课程块叠在底格上方并自行消费点击，这里只收到空白区域
                onTap: selectionMode
                    ? null
                    : () => onEmptyCellActivate(date, period),
                child: Container(
                  decoration: BoxDecoration(
                    // 融入背景：普通天完全透明，仅今天列保留淡色底
                    color: isToday
                        ? AppTheme.primary.withValues(alpha: 0.06)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ),
          // WakeUp 式加号块：出现在被点过的空白节次格上
          if (activeAddPeriod != null &&
              activeAddPeriod! >= 1 &&
              activeAddPeriod! <= rowCount)
            Positioned(
              top: _topOf(activeAddPeriod!),
              left: 0,
              right: 0,
              height: WeekTimetableState.rowHeight,
              child: GestureDetector(
                onTap: () => onAddBlockTap(date, activeAddPeriod!),
                child: Center(
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(color: const Color(0xFFC9D0DD)),
                    ),
                    child: const Icon(
                      Icons.add,
                      size: 16,
                      color: Color(0xFF8A93A6),
                    ),
                  ),
                ),
              ),
            ),
          ..._buildBlocks(),
        ],
      ),
    );
  }

  /// 课程块布局：重叠的日程聚成一簇，簇内均分切列；
  /// 簇内达到 [WeekTimetable.collapseThreshold] 门时折叠成一个「N 门课」块。
  List<Widget> _buildBlocks() {
    final blocks = <Widget>[];
    var index = 0;
    while (index < items.length) {
      final cluster = <PlacedCourse>[items[index]];
      var maxEnd = items[index].endPeriod;
      var next = index + 1;
      while (next < items.length && items[next].startPeriod <= maxEnd) {
        cluster.add(items[next]);
        if (items[next].endPeriod > maxEnd) maxEnd = items[next].endPeriod;
        next++;
      }

      final clusterStart =
          cluster.map((c) => c.startPeriod).reduce((a, b) => a < b ? a : b);
      if (cluster.length >= WeekTimetable.collapseThreshold) {
        blocks.add(_positioned(
          top: _topOf(clusterStart),
          height: _heightOf(maxEnd - clusterStart + 1),
          child: _CollapsedBadge(
            count: cluster.length,
            marked: selectionMode &&
                cluster
                    .where((c) => c.schedule.id > 0)
                    .every((c) => selectedIds.contains(c.schedule.id)),
            locations: _locationSummary(cluster.map((c) => c.schedule)),
            onTap: () => onShowAggregate(cluster.map((c) => c.schedule).toList()),
          ),
        ));
      } else {
        final fraction = 1 / cluster.length;
        for (var i = 0; i < cluster.length; i++) {
          final course = cluster[i];
          final schedule = course.schedule;
          blocks.add(_positioned(
            top: _topOf(course.startPeriod),
            height: _heightOf(course.span),
            leftFraction: fraction * i,
            widthFraction: fraction,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => _handleBlockTap(schedule),
              child: _CourseBlock(
                schedule: schedule,
                color: courseBlockColor(schedule.title),
                selected: schedule.id > 0 && selectedIds.contains(schedule.id),
              ),
            ),
          ));
        }
      }
      index = next;
    }
    return blocks;
  }

  String _locationSummary(Iterable<Schedule> items) {
    final seen = <String>{};
    for (final item in items) {
      final text = item.location?.trim() ?? '';
      seen.add(text.isEmpty ? '地点待确认' : text);
    }
    return seen.join(' / ');
  }

  /// 块定位：左右各留 0.5 边距，簇内按 [leftFraction]/[widthFraction] 切分列宽。
  Widget _positioned({
    required double top,
    required double height,
    double leftFraction = 0,
    double widthFraction = 1,
    required Widget child,
  }) {
    final inner = width - 1;
    return Positioned(
      top: top,
      height: height,
      left: 0.5 + leftFraction * inner,
      width: widthFraction * inner,
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: child,
      ),
    );
  }
}

/// 课程块：实底色 + 课名（两行省略）+ 教室（一行省略）。
class _CourseBlock extends StatelessWidget {
  const _CourseBlock({
    required this.schedule,
    required this.color,
    required this.selected,
  });

  final Schedule schedule;
  final Color color;
  final bool selected;

  // WakeUp 式排版：课名优先占据全部可用空间（自由换行），地点紧随其后。
  // 行数按块的实际高度精确计算，超出部分直接裁剪——不出现省略号，
  // 也不会因为文字超出块边界而画出溢出条纹。
  static const double _titleLineHeight = 10 * 1.15;
  static const double _locationLineHeight = 8.5 * 1.15;
  static const double _checkIconHeight = 11;

  @override
  Widget build(BuildContext context) {
    final location = schedule.location?.trim() ?? '';
    final locationText = location.isEmpty ? '地点待确认' : location;
    return Container(
      clipBehavior: Clip.hardEdge,
      padding: const EdgeInsets.fromLTRB(2.5, 1.5, 2.5, 1.5),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: selected ? Colors.white : Colors.transparent,
          width: 1.4,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final contentHeight = constraints.maxHeight -
              3 - // 上下内边距
              (selected ? _checkIconHeight : 0);
          // 地点最多 2 行：放不下 1 行时只显示课名
          final int locationLines;
          if (contentHeight < _titleLineHeight + _locationLineHeight) {
            locationLines = 0;
          } else if (contentHeight >=
              _titleLineHeight + 2 * _locationLineHeight) {
            locationLines = 2;
          } else {
            locationLines = 1;
          }
          final titleLines = ((contentHeight -
                      locationLines * _locationLineHeight) /
                  _titleLineHeight)
              .floor()
              .clamp(1, 30);
          return Column(
            mainAxisSize: MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selected)
                const Padding(
                  padding: EdgeInsets.only(bottom: 1),
                  child: Icon(Icons.check_circle, size: 10, color: Colors.white),
                ),
              Text(
                schedule.title,
                maxLines: titleLines,
                overflow: TextOverflow.clip,
                softWrap: true,
                style: const TextStyle(
                  fontSize: 10,
                  height: 1.15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              if (locationLines > 0)
                Text(
                  locationText,
                  maxLines: locationLines,
                  overflow: TextOverflow.clip,
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 8.5,
                    height: 1.15,
                    color: Colors.white.withValues(alpha: 0.88),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// 折叠块：「N 门课」+ 去重教室，点击弹窗逐条查看。
class _CollapsedBadge extends StatelessWidget {
  const _CollapsedBadge({
    required this.count,
    required this.marked,
    required this.locations,
    required this.onTap,
  });

  final int count;
  final bool marked;
  final String locations;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: AppTheme.primary.withValues(alpha: marked ? 0.85 : 0.75),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: marked ? Colors.white : Colors.transparent,
            width: 1.4,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$count 门课',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 10.5,
                height: 1.15,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                locations,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 8.5,
                  height: 1.15,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
              ),
            ),
            if (marked)
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.check_circle, size: 11, color: Colors.white),
              ),
          ],
        ),
      ),
    );
  }
}

/// 表头左上角：月份角格（如 12 / 月）。
class _MonthCell extends StatelessWidget {
  const _MonthCell({required this.month});

  final int month;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          '$month',
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppTheme.textMuted,
          ),
        ),
        const Text(
          '月',
          style: TextStyle(
            fontSize: 9,
            height: 1.2,
            color: Color(0xFF9AA3B5),
          ),
        ),
      ],
    );
  }
}

/// 表头某天：星期几 + 月/日；今天高亮。
class _HeaderCell extends StatelessWidget {
  const _HeaderCell({required this.date, required this.today});

  final DateTime date;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final isToday = date == today;
    // WakeUp 式极简表头：星期精简为一个汉字（一/二/…/日），日期只留日号
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          weekdays[date.weekday - 1],
          style: TextStyle(
            fontSize: 12,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
            color: isToday ? AppTheme.primary : AppTheme.textMuted,
          ),
        ),
        Text(
          '${date.day}',
          style: TextStyle(
            fontSize: 9,
            height: 1.2,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w400,
            color: isToday ? AppTheme.primary : const Color(0xFF9AA3B5),
          ),
        ),
      ],
    );
  }
}
