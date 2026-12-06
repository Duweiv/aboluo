import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 一周课表网格：7 列（周一…周日），行由"数据里真实出现的开始/结束时刻"生成。
///
/// 为什么行不从固定节次表里取：课表解析出来的时间是原始文本里的真实时间，
/// 一旦对齐到"第 1~12 节"这类固定时间，08:15 会被改写成 08:00，
/// 出现"课表与日程对不上"的错觉，因此这里严格沿用解析时间，行完全由数据决定。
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

  /// 非多选模式下点击单条课程卡片的回调
  final ValueChanged<Schedule> onEdit;

  /// 多选模式：点击卡片切换选中，而不是打开编辑
  final bool selectionMode;

  final Set<int> selectedIds;

  final ValueChanged<Schedule>? onToggleSelect;

  /// 同一格日程数达到这个值时折叠成「N 门课」。
  ///
  /// 一个网格只有几十像素宽，三门以上的课程名逐条堆叠会互相挤压、
  /// 全部退化成省略号，反而看不清；折叠成数量 + 详情弹窗信息量更大。
  static const int collapseThreshold = 3;

  /// 格子内课程名的最大字数
  static const int shortTitleLength = 6;

  /// 标题里的装饰符（★☆ 之类）在窄格里只占位置不传达信息，展示前统一去掉
  static const String decorations =
      '★☆✦✧✩✪✫✬✭✮✯✰※◆◇●○■□▲△▼▽►▸◄◂▪▫•·＊*';

  static final RegExp _whitespace = RegExp(r'\s+');

  /// 取标题前 [shortTitleLength] 个字符，超出加省略号。
  ///
  /// 用 runes 而不是 substring：标题里可能出现 emoji 等代理对字符，
  /// 按 UTF-16 截断会切出半个字符。
  static String shortTitle(String raw) {
    var title = raw;
    for (final rune in decorations.runes) {
      title = title.replaceAll(String.fromCharCode(rune), '');
    }
    title = title.replaceAll(_whitespace, '');
    if (title.isEmpty) return '未命名';
    final runes = title.runes.toList();
    if (runes.length <= shortTitleLength) return title;
    return '${String.fromCharCodes(runes.take(shortTitleLength))}…';
  }

  /// 地点文案：原文没有教室时明写「地点待确认」，不留空
  static String locationText(Schedule schedule) {
    final raw = schedule.location?.trim() ?? '';
    return raw.isEmpty ? '地点待确认' : raw;
  }

  /// 折叠格里各门课的教室去重后拼成一串，同一间教室只出现一次
  static String locationSummaryOf(Iterable<Schedule> items) {
    final seen = <String>[];
    for (final item in items) {
      final text = locationText(item);
      if (!seen.contains(text)) seen.add(text);
    }
    return seen.join(' / ');
  }

  @override
  State<WeekTimetable> createState() => _WeekTimetableState();
}

class _WeekTimetableState extends State<WeekTimetable> {
  static const double _timeColWidth = 66;
  static const double _dayColWidth = 72;
  static const double _cellMinHeight = 40;

  /// 当前展示的周一（零点）。放在组件内部，父页面切视图时不会重置到本周。
  late DateTime _weekStart;

  @override
  void initState() {
    super.initState();
    _weekStart = _mondayOf(DateTime.now());
  }

  /// 取所在周的周一（DateTime.weekday：周一 = 1 … 周日 = 7）
  static DateTime _mondayOf(DateTime value) =>
      _addDays(DateTime(value.year, value.month, value.day), -(value.weekday - 1));

  /// 用年月日重新构造，避免 Duration 跨夏令时/月末带来的偏移
  static DateTime _addDays(DateTime value, int days) =>
      DateTime(value.year, value.month, value.day + days);

  void _shiftWeek(int weeks) {
    setState(() => _weekStart = _addDays(_weekStart, weeks * 7));
  }

  void _goThisWeek() {
    final monday = _mondayOf(DateTime.now());
    if (monday == _weekStart) return;
    setState(() => _weekStart = monday);
  }

  DateTime _dateOf(int dayIndex) => _addDays(_weekStart, dayIndex);

  /// 今天（零点）。和 [_weekStart] 一样用年月日构造，比较时才不会带上时分秒
  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  String get _rangeLabel {
    final start = _weekStart;
    final end = _addDays(_weekStart, 6);
    // 跨年的一周把年份补在结束日期前，否则读不出到底是哪一年
    final endLabel = end.year == start.year
        ? '${end.month}月${end.day}日'
        : '${end.year}年${end.month}月${end.day}日';
    return '${start.year}年${start.month}月${start.day}日 - $endLabel';
  }

  @override
  Widget build(BuildContext context) {
    final weekEnd = _addDays(_weekStart, 7);
    final weekItems = widget.schedules
        .where((item) =>
            !item.startTime.isBefore(_weekStart) && item.startTime.isBefore(weekEnd))
        .toList()
      ..sort((a, b) => a.startTime.compareTo(b.startTime));

    // 行 key = (开始时刻, 结束时刻) 四元组；用 LinkedHashMap 保住插入顺序，
    // 再按时间排序，保证每次重建的行序稳定。
    final rows = <_TimeSlot, List<Schedule>>{};
    for (final item in weekItems) {
      rows.putIfAbsent(_TimeSlot.of(item), () => <Schedule>[]).add(item);
    }
    final slots = rows.keys.toList()..sort();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Card(
        // 表格里的水波纹要是不裁剪，会溢出到卡片的圆角外面
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildNavRow(),
              const SizedBox(height: 4),
              if (slots.isEmpty)
                const _WeekEmptyState()
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  // 7 列在手机上放不下，横向滚动保证每格还能看清 6 个字
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildHeaderRow(),
                      const Divider(height: 10),
                      for (final slot in slots) _buildRow(slot, rows[slot]!),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNavRow() {
    return Row(
      children: [
        IconButton(
          onPressed: () => _shiftWeek(-1),
          icon: const Icon(Icons.chevron_left, size: 18),
          tooltip: '上一周',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
        ),
        Expanded(
          child: Text(
            _rangeLabel,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          onPressed: () => _shiftWeek(1),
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

  Widget _buildHeaderRow() {
    final today = _today();
    return Row(
      children: [
        const SizedBox(width: _timeColWidth),
        for (var day = 0; day < 7; day++)
          SizedBox(
            width: _dayColWidth,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              child: _HeaderCell(
                date: _dateOf(day),
                isToday: _dateOf(day) == today,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRow(_TimeSlot slot, List<Schedule> rowItems) {
    final today = _today();
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: _timeColWidth,
              child: Padding(
                padding: const EdgeInsets.only(right: 6, top: 6),
                child: Text(
                  slot.label,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    fontSize: 9.5,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textMuted,
                  ),
                ),
              ),
            ),
            for (var day = 0; day < 7; day++)
              SizedBox(
                width: _dayColWidth,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: _buildCell(
                    items: rowItems
                        .where((item) => item.startTime.weekday - 1 == day)
                        .toList(),
                    isToday: _dateOf(day) == today,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 单元格 = 同一时间段 + 同一星期几的日程集合
  Widget _buildCell({required List<Schedule> items, required bool isToday}) {
    final decoration = BoxDecoration(
      color: isToday ? AppTheme.primary.withValues(alpha: 0.05) : const Color(0xFFFBFCFE),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(
        color: isToday ? AppTheme.primary.withValues(alpha: 0.3) : AppTheme.border,
      ),
    );

    if (items.isEmpty) {
      return Container(
        constraints: const BoxConstraints(minHeight: _cellMinHeight),
        decoration: decoration,
      );
    }

    if (items.length >= WeekTimetable.collapseThreshold) {
      // 整格可点：数量本身就是入口，点开看这一格的完整列表
      return InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => _showAggregateDialog(items),
        child: Container(
          constraints: const BoxConstraints(minHeight: _cellMinHeight),
          padding: const EdgeInsets.all(3),
          decoration: decoration,
          alignment: Alignment.center,
          child: _CollapsedBadge(
            count: items.length,
            marked: widget.selectionMode &&
                items.every((item) => widget.selectedIds.contains(item.id)),
            locations: _locationSummary(items),
          ),
        ),
      );
    }

    return Container(
      constraints: const BoxConstraints(minHeight: _cellMinHeight),
      padding: const EdgeInsets.all(3),
      decoration: decoration,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in items) _buildItem(item),
        ],
      ),
    );
  }

  String _locationSummary(Iterable<Schedule> items) =>
      WeekTimetable.locationSummaryOf(items);

  Widget _buildItem(Schedule schedule) {
    final selected = widget.selectedIds.contains(schedule.id);
    final color = schedule.type.color;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(5),
        // 多选模式下点击只切换选中，绝不触发编辑
        onTap: () {
          if (widget.selectionMode) {
            widget.onToggleSelect?.call(schedule);
          } else {
            widget.onEdit(schedule);
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: selected ? 0.3 : 0.13),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color: selected ? color : Colors.transparent,
              width: 1.2,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (selected)
                    Padding(
                      padding: const EdgeInsets.only(right: 2),
                      child: Icon(Icons.check, size: 9, color: color),
                    ),
                  // 不用 Expanded：外层用 IntrinsicHeight 撑行高，非 flex 的子节点
                  // 在固有尺寸计算上行为最确定；Row 会给文本留下剩余宽度做省略
                  Text(
                    WeekTimetable.shortTitle(schedule.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                ],
              ),
              // 教室单独一行，格子再窄也直接看得见，不用点进弹窗
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  WeekTimetable.locationText(schedule),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 8.5,
                    height: 1.15,
                    color: schedule.location?.trim().isEmpty ?? true
                        ? const Color(0xFFB45309)
                        : AppTheme.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// ≥3 门课的格子：只显示数量，详情在弹窗里逐条列出
  Future<void> _showAggregateDialog(List<Schedule> items) async {
    final sorted = [...items]..sort((a, b) => a.startTime.compareTo(b.startTime));
    final slot = _TimeSlot.of(sorted.first);
    // 弹窗是独立路由，不会随父页面重建；用局部集合即时反馈勾选状态
    final localSelected = <int>{...widget.selectedIds};

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('${Formatters.weekday(sorted.first.startTime)} ${slot.label}'),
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
                          color: item.type.color,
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
                              localSelected.contains(item.id)
                                  ? Icons.check_circle
                                  : Icons.radio_button_unchecked,
                              size: 18,
                              color: localSelected.contains(item.id)
                                  ? AppTheme.primary
                                  : const Color(0xFFC3C9D6),
                            )
                          : const Icon(Icons.edit_outlined,
                              size: 16, color: Color(0xFFC3C9D6)),
                      onTap: () {
                        if (widget.selectionMode) {
                          setDialogState(() {
                            if (!localSelected.remove(item.id)) {
                              localSelected.add(item.id);
                            }
                          });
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
      ),
    );
  }
}

/// 表头某个星期几；今天所在列高亮
class _HeaderCell extends StatelessWidget {
  const _HeaderCell({required this.date, required this.isToday});

  final DateTime date;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          Formatters.weekday(date),
          style: TextStyle(
            fontSize: 11,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
            color: isToday ? AppTheme.primary : AppTheme.textMuted,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          '${date.day}',
          style: TextStyle(
            fontSize: 10,
            height: 1.1,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w400,
            color: isToday ? AppTheme.primary : const Color(0xFF9AA3B5),
          ),
        ),
      ],
    );
  }
}

/// 折叠态的「N 门课」+ 该格所有教室
class _CollapsedBadge extends StatelessWidget {
  const _CollapsedBadge({
    required this.count,
    required this.marked,
    required this.locations,
  });

  final int count;

  /// 多选模式下整格都已选中时补一个勾，避免选中了但看不出
  final bool marked;

  /// 去重后的教室串（"文渊楼C座238 / 实验楼C102"）；没有教室时是「地点待确认」
  final String locations;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.primary.withValues(alpha: marked ? 0.2 : 0.09),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: marked ? AppTheme.primary : Colors.transparent,
          width: 1.2,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$count 门课',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 10,
              height: 1.15,
              fontWeight: FontWeight.w700,
              color: AppTheme.primary,
            ),
          ),
          // 地点不折叠：不用点进弹窗也能看到在哪上课
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Text(
              locations,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 8.5,
                height: 1.15,
                fontWeight: FontWeight.w400,
                color: AppTheme.textMuted,
              ),
            ),
          ),
          if (marked)
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.check_circle, size: 11, color: AppTheme.primary),
            ),
        ],
      ),
    );
  }
}

class _WeekEmptyState extends StatelessWidget {
  const _WeekEmptyState();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 34, horizontal: 16),
      child: Column(
        children: [
          Icon(Icons.event_busy_outlined, size: 40, color: Color(0xFFC3C9D6)),
          SizedBox(height: 10),
          Text(
            '本周没有课程',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          SizedBox(height: 4),
          Text(
            '试试切换到上一周，或到「提取」页粘贴课表文本',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}

/// 一个"开始/结束时刻"组合，作为课表行的 key。
///
/// 用值相等（重写 == / hashCode）而不是字符串 key，
/// 这样 map 查找与排序都不依赖拼字符串的格式。
class _TimeSlot implements Comparable<_TimeSlot> {
  const _TimeSlot(this.startHour, this.startMinute, this.endHour, this.endMinute);

  factory _TimeSlot.of(Schedule schedule) => _TimeSlot(
        schedule.startTime.hour,
        schedule.startTime.minute,
        schedule.endTime.hour,
        schedule.endTime.minute,
      );

  final int startHour;
  final int startMinute;
  final int endHour;
  final int endMinute;

  String get label => '${Formatters.two(startHour)}:${Formatters.two(startMinute)}-'
      '${Formatters.two(endHour)}:${Formatters.two(endMinute)}';

  int get _startMinutes => startHour * 60 + startMinute;

  int get _endMinutes => endHour * 60 + endMinute;

  @override
  int compareTo(_TimeSlot other) {
    final byStart = _startMinutes.compareTo(other._startMinutes);
    if (byStart != 0) return byStart;
    return _endMinutes.compareTo(other._endMinutes);
  }

  @override
  bool operator ==(Object other) =>
      other is _TimeSlot &&
      other.startHour == startHour &&
      other.startMinute == startMinute &&
      other.endHour == endHour &&
      other.endMinute == endMinute;

  @override
  int get hashCode => Object.hash(startHour, startMinute, endHour, endMinute);
}