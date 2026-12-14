import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/course_expansion.dart';
import '../services/local_settings_store.dart';
import '../services/period_placement.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 课程块色板：莫兰迪/雾感低饱和色。
///
/// 块的实际呈现是「色值 13% 透明度浅底 + 3px 实色左条 + 深色文字」，
/// 色板里的色值只作为点缀色（左条/描边/聚合标记）。
const List<Color> courseBlockPalette = [
  Color(0xFF8FA6C4), // 雾蓝
  Color(0xFFC9A0A0), // 灰豆沙
  Color(0xFF9DB5A0), // 鼠尾草绿
  Color(0xFFA9A3C4), // 燕麦灰紫
  Color(0xFFD4B896), // 暖沙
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
  static const double _headerHeight = 34;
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
    return _headerHeight + rows * rowHeight + (rows - 1) * rowGap;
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

  /// 「现在」时间在网格里的 y 坐标；不在节次时间范围内返回 null。
  double? _nowLineY(Map<int, (String, String)> periodMap) {
    if (periodMap.isEmpty) return null;
    final now = DateTime.now();
    final minutes = now.hour * 60 + now.minute;
    final entries = periodMap.entries.toList()
      ..sort((a, b) {
        int startOf((String, String) entry) {
          final parts = entry.$1.split(':');
          return int.parse(parts[0]) * 60 + int.parse(parts[1]);
        }

        return startOf(a.value).compareTo(startOf(b.value));
      });

    int startOf((String, String) entry) {
      final parts = entry.$1.split(':');
      return int.parse(parts[0]) * 60 + int.parse(parts[1]);
    }

    int endOf((String, String) entry) {
      final parts = entry.$2.split(':');
      return int.parse(parts[0]) * 60 + int.parse(parts[1]);
    }

    final firstStart = startOf(entries.first.value);
    final lastEnd = endOf(entries.last.value);
    if (minutes < firstStart || minutes >= lastEnd) return null;

    for (final entry in entries) {
      final startM = startOf(entry.value);
      final endM = endOf(entry.value);
      final rowTop = (entry.key - 1) *
          (WeekTimetableState.rowHeight + WeekTimetableState.rowGap);
      if (minutes < startM) {
        // 课间：贴在下一节的上边界
        return rowTop;
      }
      if (minutes < endM) {
        return rowTop +
            (minutes - startM) / (endM - startM) * WeekTimetableState.rowHeight;
      }
    }
    return null;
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
        // 视口高度不足（如小屏手机）时允许页面纵向滚动，避免表头 + 网格溢出
        return SingleChildScrollView(
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // 左上角月份角格（WakeUp 式：月份贴在最左，与星期表头同行）
                SizedBox(
                  width: _timeColWidth,
                  height: _headerHeight,
                  child: _MonthCell(month: weekStart.month),
                ),
                for (var day = 0; day < 7; day++)
                  SizedBox(
                    width: dayWidth,
                    height: _headerHeight,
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
                      nowLineY: weekStart.add(Duration(days: day)) == today
                          ? _nowLineY(periodMap)
                          : null,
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
        ),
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
                        fontSize: 7.5,
                        height: 1.15,
                        color: Color(0xFFC4C9D6),
                      ),
                    ),
                    // WakeUp 式：每节同时标注结束时刻
                    Text(
                      periodMap[period]!.$2,
                      style: const TextStyle(
                        fontSize: 7.5,
                        height: 1.15,
                        color: Color(0xFFC4C9D6),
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
    this.nowLineY,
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

  /// 「现在」时间线的 y 坐标（仅今天列、且当前时间落在节次范围内）
  final double? nowLineY;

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
          // 今天列：整列轻微高亮（空白格不单独着色，留白也是设计）
          if (isToday)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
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
                child: const SizedBox.expand(),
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
          // 当前时间线：细红线 + 左缘圆点（WakeUp/日历应用常见）
          if (nowLineY != null)
            Positioned(
              top: nowLineY! - 0.8,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      height: 1.6,
                      color: const Color(0xFFE5484D),
                    ),
                    Positioned(
                      left: -1,
                      top: -1.7,
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFFE5484D),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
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
              borderRadius: BorderRadius.circular(12),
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

  /// 块定位：左右各留 0.5 边距，簇内按 [leftFraction]/[widthFraction] 切分列宽；
  /// 每块左右各让 0.75px（相邻卡片间隙 1.5px），让卡片尽量填满当天列。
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
        padding: const EdgeInsets.symmetric(horizontal: 0.75),
        child: child,
      ),
    );
  }
}

/// 课程块按可用高度排版。地点分为楼名和教室号，窄列也可以换行。
class _CourseBlock extends StatelessWidget {
  const _CourseBlock({
    required this.schedule,
    required this.color,
    required this.selected,
  });

  final Schedule schedule;
  final Color color;
  final bool selected;

  static const Color _textColor = Color(0xFF3A4152);
  static const double _checkIconHeight = 11;
  static const TextStyle _titleStyle = TextStyle(
    fontSize: 10,
    height: 1.2,
    fontWeight: FontWeight.w600,
    color: _textColor,
  );
  static const TextStyle _locationStyle = TextStyle(
    fontSize: 9,
    height: 1.2,
    color: Color(0xFF606675),
  );
  static const TextStyle _roomStyle = TextStyle(
    fontSize: 9,
    height: 1.2,
    fontWeight: FontWeight.w600,
    color: _textColor,
  );

  // 仅在卡片上用约定俗成的短名，课程详情保留原名。
  static const Map<String, String> _shortNames = {
    '毛泽东思想和中国特色社会主义理论体系概论': '毛概',
    '习近平新时代中国特色社会主义思想概论': '习概',
    '马克思主义基本原理': '马原',
    '思想道德修养与法律基础': '思修',
    '思想道德与法治': '思修',
    '中国近现代史纲要': '近代史',
  };

  /// 把「文渊楼 C 座 129」拆成楼名「文渊楼」+ 房间号「C129」。
  /// 解析不出房间号时返回 null，退回整串显示。
  static _LocationParts? _splitLocation(String location) {
    final text = location.trim();
    if (text.isEmpty) return null;
    // 楼名 + 字母 + 可选「座/区/楼」+ 房间号：教学楼A301 / 文渊楼 C 座 129
    final withLetter = RegExp(r'^(.*?)([A-Za-z])\s*[座区楼]?\s*(\d{2,4})$')
        .firstMatch(text);
    if (withLetter != null) {
      return _LocationParts(
        withLetter.group(1)!.trim(),
        '${withLetter.group(2)}${withLetter.group(3)}',
      );
    }
    // 带连字符的房间号：教三 3-201
    final ranged = RegExp(r'^(.*?)(\d{1,3}-\d{1,4})$').firstMatch(text);
    if (ranged != null) {
      return _LocationParts(ranged.group(1)!.trim(), ranged.group(2)!);
    }
    // 纯数字房间号：教学楼 301 / 129
    final digits = RegExp(r'^(.*?)(\d{2,4})$').firstMatch(text);
    if (digits != null) {
      return _LocationParts(digits.group(1)!.trim(), digits.group(2)!);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final location = schedule.location?.trim() ?? '';
    final locationText = location.isEmpty ? '地点待确认' : location;
    final parts = _splitLocation(location);
    return Container(
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected
              ? color.withValues(alpha: 0.9)
              : color.withValues(alpha: 0.32),
          width: selected ? 1.5 : 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 左侧 3px 实色竖条
          Container(width: 3, color: color.withValues(alpha: 0.85)),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 2.5),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final height = constraints.maxHeight -
                      (selected ? _checkIconHeight : 0);
                  final title = _shortNames[schedule.title] ?? schedule.title;
                  final room = parts?.room ?? '';
                  final place = parts?.building ?? locationText;
                  final titleHeights =
                      _lineHeights(context, title, _titleStyle, width);
                  final roomHeights =
                      _lineHeights(context, room, _roomStyle, width);
                  final placeHeights =
                      _lineHeights(context, place, _locationStyle, width);
                  // 先给课名和教室号留空间，再让楼名（或自由格式地点）使用余量。
                  // 楼名允许换行，只要卡片实际放得下。
                  final firstTitleHeight =
                      titleHeights.length > 1 ? titleHeights[1] : 0.0;
                  final roomBudget = roomHeights.length > 1 &&
                          firstTitleHeight + roomHeights[1] <= height
                      ? height - firstTitleHeight
                      : height;
                  final roomLines = _linesThatFit(roomHeights, roomBudget);
                  final textHeight = height - roomHeights[roomLines];
                  final reservedPlaceHeight =
                      placeHeights.length > 1 ? placeHeights[1] : 0.0;
                  final minTitleLines = _linesThatFit(
                    titleHeights,
                    textHeight - reservedPlaceHeight,
                  ).clamp(0, 2);
                  final reservedTitleHeight = minTitleLines > 0
                      ? titleHeights[minTitleLines]
                      : firstTitleHeight <= textHeight
                          ? firstTitleHeight
                          : 0.0;
                  final placeLines = _linesThatFit(
                    placeHeights,
                    textHeight - reservedTitleHeight,
                  );
                  final titleLines = _linesThatFit(
                    titleHeights,
                    textHeight - placeHeights[placeLines],
                  );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (selected)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 1),
                          child: Icon(
                            Icons.check_circle,
                            size: 10,
                            color: color.withValues(alpha: 0.9),
                          ),
                        ),
                      if (titleLines > 0)
                        Text(
                          title,
                          maxLines: titleLines,
                          overflow: TextOverflow.ellipsis,
                          style: _titleStyle,
                        ),
                      if (placeLines > 0)
                        Text(
                          place,
                          maxLines: placeLines,
                          overflow: TextOverflow.ellipsis,
                          style: _locationStyle,
                        ),
                      if (roomLines > 0)
                        Text(
                          room,
                          maxLines: roomLines,
                          overflow: TextOverflow.ellipsis,
                          style: _roomStyle,
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 第 n 个值是实际排版前 n 行占用的高度，与 Text 使用同一宽度和文字缩放。
  static List<double> _lineHeights(
    BuildContext context,
    String text,
    TextStyle style,
    double width,
  ) {
    if (text.isEmpty || width <= 0) return [0];
    final defaults = DefaultTextStyle.of(context);
    var resolvedStyle = defaults.style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      resolvedStyle = resolvedStyle.copyWith(fontWeight: FontWeight.bold);
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: resolvedStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior: defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    )..layout(maxWidth: width);
    try {
      final heights = <double>[0];
      for (final line in painter.computeLineMetrics()) {
        heights.add(heights.last + line.height);
      }
      return heights;
    } finally {
      painter.dispose();
    }
  }

  static int _linesThatFit(List<double> heights, double availableHeight) {
    return heights.lastIndexWhere((height) => height <= availableHeight)
        .clamp(0, heights.length - 1);
  }
}

/// 地点拆分结果：楼名（可为空）+ 房间号。
class _LocationParts {
  const _LocationParts(this.building, this.room);

  final String building;
  final String room;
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
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          // 与课程块一致的浅底 + 描边；选中时描边加深
          color: AppTheme.primary.withValues(alpha: marked ? 0.18 : 0.13),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: AppTheme.primary.withValues(alpha: marked ? 0.85 : 0.32),
            width: marked ? 1.5 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$count 门课',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 10,
                height: 1.15,
                fontWeight: FontWeight.w600,
                color: Color(0xFF3A4152),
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
                  color: const Color(0xFF3A4152).withValues(alpha: 0.6),
                ),
              ),
            ),
            if (marked)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.check_circle,
                    size: 11, color: AppTheme.primary.withValues(alpha: 0.9)),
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
    // WakeUp 式极简表头：星期精简为一个汉字（一/二/…/日），日期只留日号；
    // 今天用实心圆点标记（主色圆 + 白字）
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
        if (isToday)
          Container(
            width: 17,
            height: 17,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.primary,
            ),
            child: Text(
              '${date.day}',
              style: const TextStyle(
                fontSize: 9,
                height: 1,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          )
        else
          Text(
            '${date.day}',
            style: const TextStyle(
              fontSize: 9,
              height: 1.2,
              color: Color(0xFF9AA3B5),
            ),
          ),
      ],
    );
  }
}
