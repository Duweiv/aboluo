import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/month_grid.dart';
import '../widgets/schedule_tile.dart';

/// 日历页（月历）：月历网格 + 当日日程列表。课表已拆分到独立的课表页签。
///
/// 多选状态由 HomeScreen 持有：AppBar 上的「已选 N 项 / 删除」需要和列表共用同一份选中集合，
/// 页面内部各持一份会出现"AppBar 显示 3 项、列表勾了 2 个"的错位。
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({
    super.key,
    required this.schedules,
    required this.courseColor,
    required this.onEdit,
    required this.onRefresh,
    required this.onAddSchedule,
    this.loading = false,
    this.error,
    this.selectionMode = false,
    this.selectedIds = const <int>{},
    this.onToggleSelect,
    this.onSelectAll,
    this.onClearSelection,
  });

  final List<Schedule> schedules;
  final Color Function(String) courseColor;
  final ValueChanged<Schedule> onEdit;
  final Future<void> Function() onRefresh;

  /// 「＋ 新建」入口（列表标题右侧）：参数为当前选中的日期
  final void Function(DateTime day) onAddSchedule;
  final bool loading;
  final String? error;

  /// 多选模式：点击卡片切换选中，点击不进入编辑
  final bool selectionMode;
  final Set<int> selectedIds;
  final ValueChanged<Schedule>? onToggleSelect;

  /// 全选（作用于全部日程，避免切视图后选中项"消失"）
  final VoidCallback? onSelectAll;
  final VoidCallback? onClearSelection;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  late DateTime _month;
  late DateTime _selected;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month, 1);
    _selected = MonthGrid.normalize(now);
  }

  void _changeMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta, 1);
      final now = DateTime.now();
      // 回到当前月份时默认选中今天，否则选中该月 1 号
      _selected = (_month.year == now.year && _month.month == now.month)
          ? MonthGrid.normalize(now)
          : _month;
    });
  }

  void _goToday() {
    final now = DateTime.now();
    setState(() {
      _month = DateTime(now.year, now.month, 1);
      _selected = MonthGrid.normalize(now);
    });
  }

  @override
  Widget build(BuildContext context) {
    final byDay = <DateTime, List<Schedule>>{};
    for (final schedule in widget.schedules) {
      final key = MonthGrid.normalize(schedule.startTime);
      byDay.putIfAbsent(key, () => []).add(schedule);
    }
    final dayItems = [...(byDay[_selected] ?? const <Schedule>[])]
      ..sort((a, b) => a.startTime.compareTo(b.startTime));

    // 全选是"全部日程"语义，所以判断依据是全部数据而不是当天列表。
    // 课程虚拟实例（负 id）不参与多选，只统计真实日程。
    final selectableItems =
        widget.schedules.where((item) => item.id > 0).toList();
    final allSelected = selectableItems.isNotEmpty &&
        selectableItems.every((item) => widget.selectedIds.contains(item.id));

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (widget.error != null)
            SliverToBoxAdapter(child: _Banner(error: widget.error)),
          if (widget.selectionMode)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 2, 12, 0),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '点击卡片可多选，选好后用顶部的删除按钮批量删除',
                        style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                    ),
                    TextButton(
                      onPressed:
                          allSelected ? widget.onClearSelection : widget.onSelectAll,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      child: Text(allSelected ? '取消全选' : '全选'),
                    ),
                  ],
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                IconButton(
                                  onPressed: () => _changeMonth(-1),
                                  icon: const Icon(Icons.chevron_left),
                                  tooltip: '上个月',
                                ),
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      '${_month.year}年${_month.month}月',
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () => _changeMonth(1),
                                  icon: const Icon(Icons.chevron_right),
                                  tooltip: '下个月',
                                ),
                              ],
                            ),
                          ),
                          TextButton(onPressed: _goToday, child: const Text('今天')),
                        ],
                      ),
                      MonthGrid(
                        courseColor: widget.courseColor,
                        month: _month,
                        selectedDay: _selected,
                        schedulesByDay: byDay,
                        onSelect: (date) => setState(() => _selected = date),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Row(
                children: [
                  Text(
                    Formatters.relativeDay(_selected),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${Formatters.monthDay(_selected)} ${Formatters.weekday(_selected)}',
                    style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const Spacer(),
                  // 「＋ 新建」取代原来的"N 条日程"文案，不再被悬浮按钮挡住卡片
                  TextButton.icon(
                    onPressed: () => widget.onAddSchedule(_selected),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('新建'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      textStyle: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (widget.loading && widget.schedules.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (dayItems.isEmpty)
            SliverToBoxAdapter(child: _EmptyState(selected: _selected))
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              sliver: SliverList.separated(
                itemCount: dayItems.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final schedule = dayItems[index];
                  return ScheduleTile(
                    courseColor: widget.courseColor,
                    schedule: schedule,
                    selected: schedule.id > 0 &&
                        widget.selectedIds.contains(schedule.id),
                    selectionMode: widget.selectionMode,
                    // 多选模式下点击只切换选中（课程实例不可多选），不打开编辑表单
                    onTap: widget.selectionMode
                        ? (schedule.id > 0
                            ? () => widget.onToggleSelect?.call(schedule)
                            : null)
                        : () => widget.onEdit(schedule),
                  );
                },
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({this.error});

  final String? error;

  @override
  Widget build(BuildContext context) {
    const color = Color(0xFF991B1B);
    const background = Color(0xFFFEF2F2);
    const border = Color(0xFFFECACA);
    final message = error!;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: const TextStyle(fontSize: 12, color: color)),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.selected});

  final DateTime selected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
      child: Column(
        children: [
          const Icon(Icons.event_available_outlined, size: 42, color: Color(0xFFC3C9D6)),
          const SizedBox(height: 10),
          Text(
            '${Formatters.monthDay(selected)}还没有日程',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          const Text(
            '点击右上「＋ 新建」，或到「提取」页粘贴课表文本',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}
