import 'package:flutter/material.dart';

/// 只接受周一，供导入课表与学期设置共用。
Future<DateTime?> pickTermStart(BuildContext context, {DateTime? current}) {
  final now = DateTime.now();
  final today = DateUtils.dateOnly(now);
  final firstDate = DateTime(now.year - 5);
  final lastDate = DateTime(now.year + 5, 12, 31);
  final initialDate = current != null &&
          current.weekday == DateTime.monday &&
          !current.isBefore(firstDate) &&
          !current.isAfter(lastDate)
      ? current
      : DateTime(today.year, today.month, today.day - today.weekday + 1);
  return showDatePicker(
    context: context,
    initialDate: initialDate,
    firstDate: firstDate,
    lastDate: lastDate,
    helpText: '选择第 1 周的周一',
    selectableDayPredicate: (date) => date.weekday == DateTime.monday,
  );
}
