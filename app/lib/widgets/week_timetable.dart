import 'dart:async';

import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/course_expansion.dart';
import '../services/period_placement.dart';
import '../services/weeks.dart';
import '../theme/app_theme.dart';
import '../theme/course_colors.dart';
import '../utils/formatters.dart';

/// 课表左上角标题信息：周次文本（如「第 14 周 周六」）+ 日期文本（固定今天）。
class WeekHeaderInfo {
  const WeekHeaderInfo({
    required this.weekText,
    required this.dateText,
    required this.isThisWeek,
  });

  final bool isThisWeek;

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
    required this.termStart,
    required this.periodMap,
    this.courseColor,
    this.now = DateTime.now,
    this.courses = const <Course>[],
    this.selectionMode = false,
    this.selectedIds = const <int>{},
    this.onToggleSelect,
    this.onHeaderChanged,
    this.onEmptyCellTap,
    this.onEditCourse,
  });

  final List<Schedule> schedules;
  final DateTime? termStart;
  final Map<int, (String, String)> periodMap;
  final Color Function(String)? courseColor;
  final DateTime Function() now;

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
  static const double rowHeight = 80;
  static const double rowGap = 4;
  static const double _timeColWidth = 36;
  static const double _headerHeight = 36;
  static const int _initialPage = 500;

  late final PageController _pageController;
  late final AppLifecycleListener _lifecycleListener;
  late DateTime _now;
  Timer? _clockTimer;
  int _currentPage = _initialPage;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _initialPage);
    _now = widget.now();
    _lifecycleListener = AppLifecycleListener(onResume: _refreshClock);
    _scheduleClockTick();
    _scheduleHeaderUpdate();
  }

  @override
  void didUpdateWidget(WeekTimetable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.termStart != widget.termStart) _scheduleHeaderUpdate();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _lifecycleListener.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _scheduleClockTick() {
    _clockTimer?.cancel();
    final remaining = 60000 - _now.second * 1000 - _now.millisecond;
    _clockTimer = Timer(Duration(milliseconds: remaining), _refreshClock);
  }

  void _refreshClock() {
    final previousDay = _today();
    setState(() => _now = widget.now());
    _scheduleClockTick();
    if (previousDay != _today()) _scheduleHeaderUpdate();
  }

  void _scheduleHeaderUpdate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _emitHeader();
    });
  }

  // ------------------------------------------------------------------ //
  // 周与页的换算
  // ------------------------------------------------------------------ //

  static DateTime _mondayOf(DateTime value) {
    final date = DateTime(value.year, value.month, value.day);
    return date.subtract(Duration(days: date.weekday - 1));
  }

  DateTime _today() => DateUtils.dateOnly(_now);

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

  /// 导入后，如果当前页没有课程，跳到下一周有课的页面；学期结束则看最后一周。
  void showWeekWithCourses() {
    final termStart = widget.termStart;
    if (termStart == null || !_pageController.hasClients) return;
    final weeks = {
      for (final course in widget.courses) ...course.weeksSpec.weeks,
    }.toList()..sort();
    if (weeks.isEmpty) return;
    final shownWeek = _weekStartOf(_currentPage);
    if (weeks.contains(weekNumberOf(shownWeek, termStart))) return;
    final nextWeek = weeks.firstWhere(
      (week) => !weekDate(termStart, week, DateTime.monday).isBefore(shownWeek),
      orElse: () => weeks.last,
    );
    final monday = weekDate(termStart, nextWeek, DateTime.monday);
    final base = _weekStartOf(_initialPage);
    final days = DateTime.utc(monday.year, monday.month, monday.day)
        .difference(DateTime.utc(base.year, base.month, base.day))
        .inDays;
    _pageController.jumpToPage(_initialPage + days ~/ 7);
  }

  /// 把当前页的周次 + 今天日期上报给外层（AppBar 左上角标题）。
  /// 日期固定显示今天，周次与回到本周的入口随翻页更新。
  void _emitHeader() {
    final onHeaderChanged = widget.onHeaderChanged;
    if (onHeaderChanged == null) return;
    final weekStart = _weekStartOf(_currentPage);
    final isThisWeek = _mondayOf(_today()) == weekStart;
    final today = _today();
    final weekNo = weekNumberOf(weekStart, widget.termStart);
    onHeaderChanged(WeekHeaderInfo(
      isThisWeek: isThisWeek,
      weekText: [
        if (weekNo != null) '第 $weekNo 周',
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
    final periodMap = widget.periodMap;
    final colorOf = widget.courseColor ?? assignCourseColors([
      for (final course in widget.courses) course.title,
      for (final schedule in widget.schedules) schedule.title,
    ]);
    return Padding(
      // 左侧紧贴屏幕边缘，时间列不再留外边距
      padding: const EdgeInsets.only(right: 5),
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
          itemBuilder: (context, page) {
            final grid = _buildWeekPage(
              context, _weekStartOf(page), periodMap, colorOf,
            );
            if (MediaQuery.disableAnimationsOf(context)) return grid;
            // PageView 负责横向位移，淡入跟随拖动进度，避免重建课表。
            return AnimatedBuilder(
              animation: _pageController,
              child: grid,
              builder: (context, child) {
                final position = _pageController.page ?? _currentPage.toDouble();
                final distance = (position - page).abs().clamp(0.0, 1.0);
                return Opacity(opacity: 1 - 0.24 * distance, child: child);
              },
            );
          },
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

  /// 课间贴在下一节上沿。上课前和放学后分别贴在首节上沿和末节下沿。
  double? _nowLineY(Map<int, (String, String)> periodMap, int rowCount) {
    final periods = <({int number, int start, int end})>[];
    for (final entry in periodMap.entries) {
      final start = clockToMinutes(entry.value.$1);
      final end = clockToMinutes(entry.value.$2);
      if (entry.key >= 1 && entry.key <= rowCount &&
          start != null && end != null && start < end) {
        periods.add((number: entry.key, start: start, end: end));
      }
    }
    if (periods.isEmpty) return null;
    periods.sort((a, b) => a.start.compareTo(b.start));

    final minutes = _now.hour * 60 + _now.minute;
    for (final period in periods) {
      final top = (period.number - 1) * (rowHeight + rowGap);
      if (minutes < period.start) return top;
      if (minutes < period.end) {
        return top + (minutes - period.start) /
            (period.end - period.start) * rowHeight;
      }
    }
    final last = periods.reduce((a, b) => a.end >= b.end ? a : b);
    return (last.number - 1) * (rowHeight + rowGap) + rowHeight;
  }

  Widget _buildWeekPage(
    BuildContext context,
    DateTime weekStart,
    Map<int, (String, String)> periodMap,
    Color Function(String) colorOf,
  ) {
    final weekEnd = weekStart.add(const Duration(days: 7));
    final weekItems = widget.schedules
        .where((item) =>
            !item.startTime.isBefore(weekStart) && item.startTime.isBefore(weekEnd))
        .toList();

    // 课程实体：按所看周的周次筛选，虚拟展开成本周各天的上课实例
    final termStart = widget.termStart;
    final weekNo = weekNumberOf(weekStart, termStart);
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
            courseOccurrenceOn(course, date, termStart, periodMap);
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
        // 星期和日期固定在顶部，节次和课程共用一个纵向滚动区域。
        return Stack(
          children: [
            if (_mondayOf(today) == weekStart)
              Positioned(
                left: _timeColWidth + (today.weekday - 1) * dayWidth,
                width: dayWidth,
                top: 0,
                bottom: 0,
                child: const DecoratedBox(
                  key: ValueKey('timetable-today-column'),
                  decoration: BoxDecoration(
                    color: Color(0x093B6CF6),
                    borderRadius: BorderRadius.all(Radius.circular(12)),
                  ),
                ),
              ),
            Column(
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
                Expanded(
                  child: SingleChildScrollView(
                    primary: false,
                    child: Stack(
                      children: [
                        for (var row = 2; row < rowCount; row += 2)
                          Positioned(
                            left: 0,
                            right: 0,
                            top: row * (rowHeight + rowGap) - rowGap / 2,
                            child: const ColoredBox(
                              color: Color(0x14000000),
                              child: SizedBox(height: 0.6),
                            ),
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
                                  colorOf: colorOf,
                                  rowCount: rowCount,
                                  date: weekStart.add(Duration(days: day)),
                                  now: _now,
                                  nowLineY: weekStart.add(Duration(days: day)) == today
                                      ? _nowLineY(periodMap, rowCount)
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
                                    _showAggregateDialog(items, colorOf);
                                  },
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Future<void> _showAggregateDialog(
    List<Schedule> items,
    Color Function(String) colorOf,
  ) async {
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
                        color: colorOf(item.title),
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
                      fontSize: 9.5,
                      height: 1.1,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFF8D9096),
                    ),
                  ),
                  if (periodMap.containsKey(period)) ...[
                    Text(
                      periodMap[period]!.$1,
                      style: const TextStyle(
                        fontSize: 7.5,
                        height: 1.15,
                        color: Color(0xFFA3A5AC),
                      ),
                    ),
                    // WakeUp 式：每节同时标注结束时刻
                    Text(
                      periodMap[period]!.$2,
                      style: const TextStyle(
                        fontSize: 7.5,
                        height: 1.15,
                        color: Color(0xFFA3A5AC),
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

class _AddSlotPainter extends CustomPainter {
  const _AddSlotPainter();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide <= 4) return;
    final rect = (Offset.zero & size).deflate(2);
    final outline = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(11)));
    final paint = Paint()
      ..color = const Color(0xFFB4B8BC)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final metric = outline.computeMetrics().first;
    final step = metric.length / (metric.length / 7).ceil();
    for (double start = 0; start < metric.length; start += step) {
      canvas.drawPath(metric.extractPath(start, start + step * 0.52), paint);
    }
  }

  @override
  bool shouldRepaint(_AddSlotPainter oldDelegate) => false;
}

/// 一天的列：节次行底格（点击出加号块）+ 课程块（重叠时切列，≥3 门折叠）。
class _DayColumn extends StatelessWidget {
  const _DayColumn({
    required this.width,
    required this.items,
    required this.colorOf,
    required this.rowCount,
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
    required this.now,
    this.nowLineY,
  });

  /// 列宽（页内 LayoutBuilder 算好后传入）
  final double width;
  final List<PlacedCourse> items;
  final Color Function(String) colorOf;
  final int rowCount;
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
  final DateTime now;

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
                behavior: HitTestBehavior.opaque,
                onTap: selectionMode
                    ? null
                    : () {
                        if (activeAddPeriod == period) {
                          onAddBlockTap(date, period);
                        } else {
                          onEmptyCellActivate(date, period);
                        }
                      },
                child: activeAddPeriod == period
                    ? const CustomPaint(
                        key: ValueKey('timetable-add-slot'),
                        painter: _AddSlotPainter(),
                        child: Center(
                          child: Icon(
                            Icons.add,
                            size: 22,
                            color: Color(0xFF9CA2A6),
                            semanticLabel: '添加课程或日程',
                          ),
                        ),
                      )
                    : const SizedBox.expand(),
              ),
            ),
          ..._buildBlocks(),
          // 当前时间线：细红线 + 左缘圆点（WakeUp/日历应用常见）
          if (nowLineY != null)
            Positioned(
              top: (nowLineY! - 0.8).clamp(0.0, columnHeight - 1.6),
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      key: const ValueKey('timetable-now-line'),
                      height: 1.6,
                      color: const Color(0xFFE27366),
                    ),
                    Positioned(
                      left: -1,
                      top: -1.7,
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFFE27366),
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
          final today = !selectionMode && DateUtils.isSameDay(date, now);
          final ended = today && !now.isBefore(schedule.endTime);
          final ongoing = today && !ended && !now.isBefore(schedule.startTime);
          blocks.add(_positioned(
            top: _topOf(course.startPeriod),
            height: _heightOf(course.span),
            leftFraction: fraction * i,
            widthFraction: fraction,
            child: _PressableCourse(
              onTap: () => _handleBlockTap(schedule),
              child: Opacity(
                opacity: ended ? 0.76 : 1,
                child: _CourseBlock(
                  schedule: schedule,
                  color: colorOf(schedule.title),
                  ongoing: ongoing,
                  selected: schedule.id > 0 && selectedIds.contains(schedule.id),
                ),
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

  /// 相邻日期留 4px，窄屏留 3px，重叠课程之间仅留 2px。
  Widget _positioned({
    required double top,
    required double height,
    double leftFraction = 0,
    double widthFraction = 1,
    required Widget child,
  }) {
    final margin = width < 42 ? 0.5 : 1.0;
    final inner = width - 2 * margin;
    return Positioned(
      top: top,
      height: height,
      left: margin + leftFraction * inner,
      width: widthFraction * inner,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: child,
      ),
    );
  }
}

const _courseRadius = BorderRadius.all(Radius.circular(7));

class _PressableCourse extends StatefulWidget {
  const _PressableCourse({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_PressableCourse> createState() => _PressableCourseState();
}

class _PressableCourseState extends State<_PressableCourse> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return InkWell(
      borderRadius: _courseRadius,
      onTap: widget.onTap,
      onHighlightChanged: (pressed) {
        if (mounted) setState(() => _pressed = pressed);
      },
      child: AnimatedScale(
        scale: _pressed && !reducedMotion ? 0.98 : 1,
        duration: const Duration(milliseconds: 95),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// 课程块按可用高度排版。地点分为楼名和教室号，窄列也可以换行。
class _CourseBlock extends StatelessWidget {
  const _CourseBlock({
    required this.ongoing,
    required this.schedule,
    required this.color,
    required this.selected,
  });

  final Schedule schedule;
  final bool ongoing;
  final Color color;
  final bool selected;

  static final _fourCharacters = RegExp(r'^[一-鿿]{4}$');
  static const Color _textColor = Color(0xFF202631);
  static const double _checkIconHeight = 11;
  static const TextStyle _titleStyle = TextStyle(
    fontSize: 12,
    height: 1.2,
    fontWeight: FontWeight.w600,
    color: _textColor,
  );
  static const TextStyle _locationStyle = TextStyle(
    fontSize: 10,
    height: 1.2,
    fontWeight: FontWeight.w400,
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

  static final _suffix = RegExp(r'\s*[(（][^()（）]+[)）]$');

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
    final tone = HSLColor.fromColor(color);
    final accent = courseAccentColor(color, ongoing: ongoing);
    final baseLocationStyle = _locationStyle.copyWith(
      color: tone.withSaturation(0.26).withLightness(0.14).toColor()
          .withValues(alpha: 0.70),
    );
    return Container(
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        color: color,
        borderRadius: _courseRadius,
        border: selected ? Border.all(color: _textColor, width: 1.5) : null,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (ongoing)
            Positioned(
              right: 3,
              top: 3,
              child: Semantics(
                label: '进行中',
                child: DecoratedBox(
                  key: const ValueKey('course-ongoing-dot'),
                  decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                  child: const SizedBox.square(dimension: 5),
                ),
              ),
            ),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 45;
              final inset = compact
                  ? const EdgeInsets.symmetric(horizontal: 2, vertical: 4)
                  : const EdgeInsets.symmetric(horizontal: 3, vertical: 5);
              final width = constraints.maxWidth - inset.horizontal;
              final locationStyle = width < 30
                  ? baseLocationStyle.copyWith(fontSize: 9)
                  : baseLocationStyle;
              final gap = constraints.maxHeight > 100 ? 9.0 : 3.0;
              final height = constraints.maxHeight - inset.vertical - gap -
                  (selected ? _checkIconHeight : 0);
              final title = _shortNames[schedule.title] ?? schedule.title;
              final room = parts?.room ?? '';
              final place = parts?.building ?? locationText;
              final titleHeights =
                  _lineHeights(context, title, _titleStyle, width);
              final roomHeights =
                  _lineHeights(context, room, locationStyle, width);
              final placeHeights =
                  _lineHeights(context, place, locationStyle, width);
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

              // 只在显示不全时去掉末尾括注，完整名称仍用于详情和配色。
              final shortTitle = titleHeights.length - 1 > titleLines
                  ? title.replaceFirst(_suffix, '').trim()
                  : title;
              // 四字课名尽量排成两行，每行两字，避免单字落在最后一行。
              final balance = _fourCharacters.hasMatch(title) &&
                  titleHeights.length == 3 && titleLines == 2;
              final content = Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (selected)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 1),
                      child: Icon(
                        Icons.check_circle,
                        size: 10,
                        color: _textColor,
                      ),
                    ),
                  if (titleLines > 0)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: balance
                            ? MediaQuery.textScalerOf(context).scale(12) * 2.5
                            : width,
                      ),
                      child: Text(
                        shortTitle.isEmpty ? title : shortTitle,
                        semanticsLabel: schedule.title,
                        textAlign: TextAlign.center,
                        maxLines: titleLines,
                        overflow: TextOverflow.ellipsis,
                        style: _titleStyle.copyWith(
                          color: tone.withSaturation(0.50).withLightness(0.23).toColor(),
                        ),
                      ),
                    ),
                  if (titleLines > 0 && (placeLines > 0 || roomLines > 0))
                    SizedBox(height: gap),
                  if (placeLines > 0)
                    Text(
                      place,
                      maxLines: placeLines,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: locationStyle,
                    ),
                  if (roomLines > 0)
                    Text(
                      room,
                      maxLines: roomLines,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: locationStyle,
                    ),
                ],
              );
              return Padding(padding: inset, child: content);
            },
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
    // 今天用蓝色圆底和白色日期标记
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
            width: 16,
            height: 16,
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
                fontWeight: FontWeight.w600,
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
