import 'package:flutter/material.dart';

import '../models/schedule.dart';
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

/// WakeUp 式周课表：固定节次行、课程块跨节次、左右滑动按周切换。
///
/// 行模型见 `services/period_placement.dart`；配色按课名（[courseBlockColor]）。
/// 组件整体是一个固定高度的盒子（放进外层滚动列表），横向翻页由
/// [PageView] 承担，初始页对应"本周所在周"。
class WeekTimetable extends StatefulWidget {
  const WeekTimetable({
    super.key,
    required this.schedules,
    required this.onEdit,
    this.selectionMode = false,
    this.selectedIds = const <int>{},
    this.onToggleSelect,
  });

  final List<Schedule> schedules;

  /// 非多选模式下点击课程块的回调
  final ValueChanged<Schedule> onEdit;

  /// 多选模式：点击课程块切换选中，而不是打开编辑
  final bool selectionMode;

  final Set<int> selectedIds;

  final ValueChanged<Schedule>? onToggleSelect;

  /// 同一位置重叠的课达到这个数时折叠成「N 门课」。
  static const int collapseThreshold = 3;

  @override
  State<WeekTimetable> createState() => _WeekTimetableState();
}

class _WeekTimetableState extends State<WeekTimetable> {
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

  void _shiftPage(int delta) {
    _pageController.animateToPage(
      _currentPage + delta,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  void _goThisWeek() {
    if (_currentPage == _initialPage) return;
    _pageController.animateToPage(
      _initialPage,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  /// 周标签：有学期起点时显示「第 N 周 · 日期范围」，否则只显示范围。
  String _weekLabel(DateTime weekStart) {
    final weekEnd = weekStart.add(const Duration(days: 6));
    final crossYear = weekEnd.year != weekStart.year;
    final range = '${weekStart.month}/${weekStart.day}'
        ' - '
        '${crossYear ? "${weekEnd.year}/" : ""}${weekEnd.month}/${weekEnd.day}';
    final term = _termStart;
    if (term != null) {
      final termMonday = _mondayOf(term);
      final diffDays = weekStart.difference(termMonday).inDays;
      if (diffDays >= 0 && diffDays % 7 == 0) {
        final weekNo = diffDays ~/ 7 + 1;
        if (weekNo >= 1 && weekNo <= 30) return '第 $weekNo 周 · $range';
      }
    }
    return range;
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
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildNavRow(),
              const SizedBox(height: 2),
              SizedBox(
                height: _gridHeight(periodMap),
                child: PageView.builder(
                  controller: _pageController,
                  onPageChanged: (page) => setState(() => _currentPage = page),
                  itemBuilder: (context, page) =>
                      _buildWeekPage(context, _weekStartOf(page), periodMap),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _gridHeight(Map<int, (String, String)> periodMap) {
    final rows = rowCountFor(periodMap, const []);
    // 表头(28) + 行数 × 行高 + 行间 gap
    return 28 + rows * rowHeight + (rows - 1) * rowGap;
  }

  Widget _buildNavRow() {
    final weekStart = _weekStartOf(_currentPage);
    return Row(
      children: [
        IconButton(
          onPressed: () => _shiftPage(-1),
          icon: const Icon(Icons.chevron_left, size: 18),
          tooltip: '上一周',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
        ),
        Expanded(
          child: Text(
            _weekLabel(weekStart),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          onPressed: () => _shiftPage(1),
          icon: const Icon(Icons.chevron_right, size: 18),
          tooltip: '下一周',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
        ),
        TextButton(
          onPressed: _goThisWeek,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 30),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
          child: const Text('本周'),
        ),
      ],
    );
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
                const SizedBox(width: _timeColWidth),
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
                      onEdit: widget.onEdit,
                      onShowAggregate: _showAggregateDialog,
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
                    trailing: widget.selectionMode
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
                      if (widget.selectionMode) {
                        widget.onToggleSelect?.call(item);
                      } else {
                        Navigator.of(dialogContext).pop();
                        widget.onEdit(item);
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
            height: _WeekTimetableState.rowHeight +
                (period < rowCount ? _WeekTimetableState.rowGap : 0),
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
                  if (periodMap.containsKey(period))
                    Text(
                      periodMap[period]!.$1,
                      style: const TextStyle(
                        fontSize: 8,
                        height: 1.15,
                        color: Color(0xFF9AA3B5),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 一天的列：节次行底格 + 课程块（重叠时切列，≥3 门折叠）。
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
    required this.onShowAggregate,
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
  final ValueChanged<List<Schedule>> onShowAggregate;

  double _topOf(int period) =>
      (period - 1) * (_WeekTimetableState.rowHeight + _WeekTimetableState.rowGap);

  double _heightOf(int span) =>
      span * _WeekTimetableState.rowHeight + (span - 1) * _WeekTimetableState.rowGap;

  @override
  Widget build(BuildContext context) {
    final columnHeight =
        rowCount * _WeekTimetableState.rowHeight + (rowCount - 1) * _WeekTimetableState.rowGap;
    return SizedBox(
      height: columnHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 节次行底格
          for (var period = 1; period <= rowCount; period++)
            Positioned(
              top: _topOf(period),
              left: 0,
              right: 0,
              height: _WeekTimetableState.rowHeight,
              child: Container(
                decoration: BoxDecoration(
                  color: isToday
                      ? AppTheme.primary.withValues(alpha: 0.045)
                      : const Color(0xFFFBFCFE),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isToday
                        ? AppTheme.primary.withValues(alpha: 0.25)
                        : AppTheme.border,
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
                cluster.every((c) => selectedIds.contains(c.schedule.id)),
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
              onTap: () {
                if (selectionMode) {
                  onToggleSelect?.call(schedule);
                } else {
                  onEdit(schedule);
                }
              },
              child: _CourseBlock(
                schedule: schedule,
                color: courseBlockColor(schedule.title),
                selected: selectedIds.contains(schedule.id),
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

  @override
  Widget build(BuildContext context) {
    final location = schedule.location?.trim() ?? '';
    return Container(
      padding: const EdgeInsets.fromLTRB(3, 2, 3, 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: selected ? Colors.white : Colors.transparent,
          width: 1.4,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (selected)
            const Padding(
              padding: EdgeInsets.only(bottom: 1),
              child: Icon(Icons.check_circle, size: 10, color: Colors.white),
            ),
          Text(
            schedule.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 10.5,
              height: 1.15,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          Text(
            location.isEmpty ? '地点待确认' : location,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 9,
              height: 1.1,
              color: Colors.white.withValues(alpha: 0.85),
            ),
          ),
        ],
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

/// 表头某天：星期几 + 月/日；今天高亮。
class _HeaderCell extends StatelessWidget {
  const _HeaderCell({required this.date, required this.today});

  final DateTime date;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final isToday = date == today;
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          weekdays[date.weekday - 1],
          style: TextStyle(
            fontSize: 11,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
            color: isToday ? AppTheme.primary : AppTheme.textMuted,
          ),
        ),
        Text(
          '${date.month}/${date.day}',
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
