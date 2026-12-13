import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../theme/app_theme.dart';
import 'week_timetable.dart' show courseBlockColor;

/// 自绘的月历网格。
///
/// 没有引入第三方日历库：需求只需要"月视图 + 每天的类型色点"，
/// 自绘能完全控制样式，也避免额外的原生依赖。
class MonthGrid extends StatelessWidget {
  const MonthGrid({
    super.key,
    required this.month,
    required this.selectedDay,
    required this.schedulesByDay,
    required this.onSelect,
  });

  /// 该月任意一天
  final DateTime month;
  final DateTime selectedDay;
  final Map<DateTime, List<Schedule>> schedulesByDay;
  final ValueChanged<DateTime> onSelect;

  /// 归一化成"当天零点"，作为 Map 的 key
  static DateTime normalize(DateTime value) => DateTime(value.year, value.month, value.day);

  static const List<String> _headers = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final firstDay = DateTime(month.year, month.month, 1);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = firstDay.weekday - 1; // 周一 = 0
    final cells = ((leading + daysInMonth) / 7).ceil() * 7;
    final today = normalize(DateTime.now());
    final selected = normalize(selectedDay);

    return Column(
      children: [
        Row(
          children: _headers
              .map((label) => Expanded(
                    child: Center(
                      child: Text(
                        label,
                        style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                    ),
                  ))
              .toList(),
        ),
        const SizedBox(height: 6),
        for (var week = 0; week < cells ~/ 7; week++)
          Row(
            children: List.generate(7, (index) {
              final offset = week * 7 + index - leading;
              final date = firstDay.add(Duration(days: offset));
              final inMonth = date.month == month.month;
              final dayItems = schedulesByDay[normalize(date)] ?? const <Schedule>[];
              return Expanded(
                child: _DayCell(
                  date: date,
                  inMonth: inMonth,
                  isToday: normalize(date) == today,
                  isSelected: normalize(date) == selected,
                  items: dayItems,
                  onTap: inMonth ? () => onSelect(normalize(date)) : null,
                ),
              );
            }),
          ),
      ],
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.inMonth,
    required this.isToday,
    required this.isSelected,
    required this.items,
    required this.onTap,
  });

  final DateTime date;
  final bool inMonth;
  final bool isToday;
  final bool isSelected;
  final List<Schedule> items;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    // 最多展示 3 个类型色点，超出用 +N 表示。
    // 课程（上课日）用课表色 + 低对比度小点；考试/作业/手动日程等用强调色大点。
    final dots = <_DayDot>[];
    for (final item in items) {
      final isCourse = item.type == ScheduleType.course;
      final color = isCourse
          ? courseBlockColor(item.title)
          : item.type.color;
      if (!dots.any((dot) => dot.color == color && dot.muted == isCourse)) {
        dots.add(_DayDot(color: color, muted: isCourse));
      }
    }
    final visibleDots = dots.take(3).toList();
    final overflow = dots.length - visibleDots.length;

    final Color numberColor;
    if (isSelected) {
      numberColor = Colors.white;
    } else if (isToday) {
      numberColor = AppTheme.primary;
    } else if (inMonth) {
      numberColor = const Color(0xFF1F2937);
    } else {
      numberColor = const Color(0xFFC3C9D6);
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        height: 48,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                // 选中 = 实心圆；今天 = 细描边圆环常驻（两者可叠加：
                // 选中今天时实心圆内加白环，仍能认出是今天）
                shape: BoxShape.circle,
                color: isSelected ? AppTheme.primary : Colors.transparent,
                border: isToday
                    ? Border.all(
                        color: isSelected
                            ? Colors.white.withValues(alpha: 0.9)
                            : AppTheme.primary,
                        width: 1.5,
                      )
                    : null,
              ),
              child: Text(
                '${date.day}',
                style: TextStyle(
                  fontSize: 13,
                  height: 1,
                  color: numberColor,
                  fontWeight: isSelected || isToday ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 3),
            SizedBox(
              height: 6,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final dot in visibleDots)
                    Container(
                      width: dot.muted ? 3 : 4.5,
                      height: dot.muted ? 3 : 4.5,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: dot.muted
                            ? dot.color.withValues(alpha: 0.5)
                            : dot.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                  if (overflow > 0)
                    Text(
                      '+$overflow',
                      style: const TextStyle(fontSize: 8, color: AppTheme.textMuted, height: 1),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 日历上的类型色点：muted 表示低对比度（上课日），否则是强调色。
class _DayDot {
  const _DayDot({required this.color, required this.muted});

  final Color color;
  final bool muted;
}