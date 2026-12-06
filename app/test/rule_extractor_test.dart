import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/rule_extractor.dart';

void main() {
  // 基准日期固定，避免测试随时间漂移：2026-12-07 是周一
  final base = DateTime(2026, 12, 7);

  group('extractWithRules', () {
    test('课程行：周一 3-4节 教学楼', () {
      final (items, warnings) = extractWithRules(
        '高等数学 周一 第3-4节 教学楼A301',
        baseDate: base,
      );
      expect(items, hasLength(1));
      expect(items.first.title, '高等数学');
      expect(items.first.type, ScheduleType.course);
      expect(items.first.location, '教学楼A301');
      expect(items.first.startTime, DateTime(2026, 12, 7, 10, 0));
      expect(items.first.endTime, DateTime(2026, 12, 7, 11, 40));
      expect(warnings, isEmpty);
    });

    test('截止作业：11月20日 23:59', () {
      final (items, warnings) = extractWithRules(
        '操作系统作业3 截止 11月20日 23:59',
        baseDate: base,
      );
      expect(items, hasLength(1));
      // 与后端行为一致：截止词会保留在标题里，统一加"截止："前缀
      expect(items.first.title, startsWith('截止：'));
      expect(items.first.title, contains('操作系统作业3'));
      expect(items.first.type, ScheduleType.homework);
      // 截止时刻作为结束时间，向前 30 分钟作为提醒窗口
      expect(items.first.endTime, DateTime(2026, 11, 20, 23, 59));
      expect(items.first.startTime, DateTime(2026, 11, 20, 23, 29));
      expect(warnings, isEmpty);
    });

    test('相对日期 + 时间区间', () {
      final (items, _) = extractWithRules(
        '明天下午 14:00-16:00 在图书馆报告厅 参加开题答辩',
        baseDate: base,
      );
      expect(items, hasLength(1));
      expect(items.first.startTime, DateTime(2026, 12, 8, 14, 0));
      expect(items.first.endTime, DateTime(2026, 12, 8, 16, 0));
      expect(items.first.location, '图书馆报告厅');
      expect(items.first.type, ScheduleType.activity);
    });

    test('完整年月日 + 单时刻', () {
      final (items, _) = extractWithRules(
        '2026年11月18日 08:00 计算机组成原理 实验楼B204',
        baseDate: base,
      );
      expect(items, hasLength(1));
      expect(items.first.startTime, DateTime(2026, 11, 18, 8, 0));
      // "计算机组成原理"不含类型关键词 → 判为 task，默认 60 分钟（与后端一致）
      expect(items.first.type, ScheduleType.task);
      expect(items.first.endTime, DateTime(2026, 11, 18, 9, 0));
    });

    test('多行课程表按行拆分', () {
      final (items, _) = extractWithRules(
        '高等数学 周一 3-4节 教学楼A301\n'
        '大学英语 周二 1-2节 文科楼B102\n'
        '数据结构 周三 5-6节 实验楼C201',
        baseDate: base,
      );
      expect(items, hasLength(3));
      expect(items[0].title, '高等数学');
      expect(items[1].title, '大学英语');
      expect(items[2].title, '数据结构');
    });

    test('每周重复课程只生成一次并提示', () {
      final (items, warnings) = extractWithRules(
        '高等数学 每周一 3-4节 教学楼A301',
        baseDate: base,
      );
      expect(items, hasLength(1));
      expect(
        warnings.any((warning) => warning.contains('每周重复')),
        isTrue,
      );
    });

    test('没有时间的文本不编造日程', () {
      final (items, warnings) = extractWithRules(
        '关于期末复习的几点说明',
        baseDate: base,
      );
      expect(items, isEmpty);
      expect(warnings, isNotEmpty);
    });

    test('emoji 装饰不影响识别', () {
      final (items, _) = extractWithRules(
        '🕑活动时间：12月10日 19:00\n地点：大学生活动中心',
        baseDate: base,
      );
      expect(items, hasLength(1));
      expect(items.first.startTime, DateTime(2026, 12, 10, 19, 0));
    });

    test('跨零点区间顺延到次日', () {
      final (items, _) = extractWithRules(
        '跨年晚会 12月31日 22:00-01:00 大礼堂',
        baseDate: base,
      );
      expect(items, hasLength(1));
      expect(items.first.endTime, DateTime(2027, 1, 1, 1, 0));
    });
  });
}
