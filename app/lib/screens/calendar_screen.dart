import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/month_grid.dart';
import '../widgets/schedule_tile.dart';
import '../widgets/week_timetable.dart';

/// 日历页的两种视图
enum _CalendarView { month, timetable }

/// 日历页：上方视图切换（月历 / 课表），月历模式再跟一段当日日程列表。
///
/// 多选状态由 HomeScreen 持有：AppBar 上的「已选 N 项 / 删除」需要和列表共用同一份选中集合，
/// 页面内部各持一份会出现"AppBar 显示 3 项、列表勾了 2 个"的错位。
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({
    super.key,
    required this.schedules,
    required this.onEdit,
    required this.onRefresh,
    this.loading = false,
    this.error,
    this.offline = false,
    this.selectionMode = false,
    this.selectedIds = const <int>{},
    this.onToggleSelect,
    this.onSelectAll,
    this.onClearSelection,
  });

  final List<Schedule> schedules;
  final ValueChanged<Schedule> onEdit;
  final Future<void> Function() onRefresh;
  final bool loading;
  final String? error;

  /// 是否展示的是本地缓存（断网时的提示）
  final bool offline;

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

  /// 默认月历，保证老用户进来看到的行为和以前完全一致
  _CalendarView _view = _CalendarView.month;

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

    // 全选是"全部日程"语义，所以判断依据是全部数据而不是当天列表
    final allSelected = widget.schedules.isNotEmpty &&
        widget.schedules.every((item) => widget.selectedIds.contains(item.id));

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (widget.offline || widget.error != null)
            SliverToBoxAdapter(child: _Banner(error: widget.error, offline: widget.offline)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  _ViewSwitcher(
                    view: _view,
                    onChanged: (value) => setState(() => _view = value),
                  ),
                  const Spacer(),
                  if (widget.selectionMode)
                    Text(
                      '已选 ${widget.selectedIds.length} 项',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.primary,
                      ),
                    ),
                ],
              ),
            ),
          ),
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
          if (_view == _CalendarView.timetable)
            SliverToBoxAdapter(
              child: WeekTimetable(
                schedules: widget.schedules,
                onEdit: widget.onEdit,
                selectionMode: widget.selectionMode,
                selectedIds: widget.selectedIds,
                onToggleSelect: widget.onToggleSelect,
              ),
            )
          else ...[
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
                            IconButton(
                              onPressed: () => _changeMonth(-1),
                              icon: const Icon(Icons.chevron_left),
                              tooltip: '上个月',
                            ),
                            Text(
                              '${_month.year}年${_month.month}月',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            IconButton(
                              onPressed: () => _changeMonth(1),
                              icon: const Icon(Icons.chevron_right),
                              tooltip: '下个月',
                            ),
                            const Spacer(),
                            TextButton(onPressed: _goToday, child: const Text('今天')),
                          ],
                        ),
                        MonthGrid(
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
                    Text(
                      '${dayItems.length} 条日程',
                      style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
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
                      schedule: schedule,
                      selected: widget.selectedIds.contains(schedule.id),
                      selectionMode: widget.selectionMode,
                      // 多选模式下点击只切换选中，不打开编辑表单
                      onTap: widget.selectionMode
                          ? () => widget.onToggleSelect?.call(schedule)
                          : () => widget.onEdit(schedule),
                    );
                  },
                ),
              ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }
}

/// 「月历 / 课表」分段控件
class _ViewSwitcher extends StatelessWidget {
  const _ViewSwitcher({required this.view, required this.onChanged});

  final _CalendarView view;
  final ValueChanged<_CalendarView> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFFEDF1F8),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment('月历', _CalendarView.month, Icons.calendar_month_outlined),
          _segment('课表', _CalendarView.timetable, Icons.grid_view_outlined),
        ],
      ),
    );
  }

  Widget _segment(String label, _CalendarView value, IconData icon) {
    final selected = view == value;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => onChanged(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          boxShadow: selected
              ? const [BoxShadow(color: Color(0x14000000), blurRadius: 4, offset: Offset(0, 1))]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: selected ? AppTheme.primary : AppTheme.textMuted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? AppTheme.primary : AppTheme.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({this.error, this.offline = false});

  final String? error;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final isError = error != null;
    final color = isError ? const Color(0xFF991B1B) : const Color(0xFF92400E);
    final background = isError ? const Color(0xFFFEF2F2) : const Color(0xFFFFFBEB);
    final border = isError ? const Color(0xFFFECACA) : const Color(0xFFFDE68A);
    final message = isError ? error! : '当前显示的是本地缓存，联网后下拉可同步最新日程';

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
          Icon(isError ? Icons.error_outline : Icons.cloud_off, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(fontSize: 12, color: color)),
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
            '点击右下角「新建日程」，或到「提取」页粘贴课表文本',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}