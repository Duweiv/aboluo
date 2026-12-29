import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 日程卡片：左侧时间、右侧内容，类型用颜色条区分。
///
/// 课程条目的色条和标签用该课在课表里的配色，
/// 其余类型用类型色；卡片尾部用「已结束」小标签表达过期状态，
/// 课名本身不加删除线，长课名更好读。
class ScheduleTile extends StatelessWidget {
  const ScheduleTile({
    super.key,
    required this.schedule,
    required this.courseColor,
    this.onTap,
    this.showDate = false,
    this.selected = false,
    this.selectionMode = false,
  });

  final Schedule schedule;
  final Color Function(String) courseColor;
  final VoidCallback? onTap;

  /// 列表跨天展示时，在标题上方补一行日期
  final bool showDate;

  /// 多选模式下是否已选中：卡片轻微染色 + 右侧显示勾选标记
  final bool selected;

  /// 多选模式：右侧换成勾选控件，替代"可进入详情"的箭头
  final bool selectionMode;

  /// 条目强调色：课程用课表配色，其他类型用类型色
  Color get _accent => schedule.type == ScheduleType.course
      ? courseColor(schedule.title)
      : schedule.type.color;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall;
    return Card(
      clipBehavior: Clip.antiAlias,
      color: selected ? AppTheme.primary.withValues(alpha: 0.06) : null,
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: AppTheme.primary, width: 1.2),
            )
          : null,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 时间列
              SizedBox(
                width: 54,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Formatters.time(schedule.startTime),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                    Text(
                      Formatters.time(schedule.endTime),
                      style: muted?.copyWith(fontSize: 11, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              // 类型色条（课程用课表配色）
              Container(
                width: 4,
                height: 42,
                decoration: BoxDecoration(
                  color: _accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showDate)
                      Text(
                        '${Formatters.relativeDay(schedule.startTime)} · ${Formatters.weekday(schedule.startTime)}',
                        style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                    Text(
                      schedule.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _Pill(
                          text: schedule.courseException?.kind.label ??
                              schedule.type.label,
                          color: schedule.courseException == null
                              ? _accent
                              : AppTheme.primary,
                        ),
                        if (schedule.location != null && schedule.location!.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.place_outlined,
                                  size: 12, color: AppTheme.textMuted),
                              const SizedBox(width: 2),
                              Flexible(
                                child: Text(
                                  schedule.location!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 11, color: AppTheme.textMuted),
                                ),
                              ),
                            ],
                          ),
                        if (schedule.remindEnabled)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.notifications_active_outlined,
                                  size: 12, color: AppTheme.textMuted),
                              const SizedBox(width: 2),
                              Text(
                                Formatters.leadTime(schedule.remindMinutes),
                                style: const TextStyle(
                                    fontSize: 11, color: AppTheme.textMuted),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              // 尾部状态：已过期的日程标「已结束」，课名保持正常显示
              if (selectionMode && schedule.id > 0)
                Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  size: 20,
                  color: selected ? AppTheme.primary : const Color(0xFFC3C9D6),
                )
              else if (!selectionMode)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (schedule.isPast) ...[
                      const _Pill(text: '已结束', color: AppTheme.textMuted),
                      const SizedBox(width: 2),
                    ],
                    if (onTap != null)
                      const Icon(Icons.chevron_right,
                          size: 18, color: Color(0xFFC3C9D6)),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}
