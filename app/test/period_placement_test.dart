import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/local_settings_store.dart';
import 'package:schedule_extract_app/services/period_placement.dart';

/// 用默认作息表构造映射，方便各用例复用。
Map<int, (String, String)> get defaultMap => {
      for (final entry in defaultPeriodEntries)
        if (int.tryParse(entry.key) != null) int.parse(entry.key): (entry.start, entry.end),
    };

Schedule course(DateTime start, DateTime end) => Schedule(
      id: 1,
      title: '测试课',
      type: ScheduleType.course,
      startTime: start,
      endTime: end,
    );

void main() {
  group('clockToMinutes', () {
    test('常规与带前导零的时刻', () {
      expect(clockToMinutes('08:20'), 8 * 60 + 20);
      expect(clockToMinutes('19:00'), 19 * 60);
      expect(clockToMinutes('0:00'), 0);
    });

    test('非法时刻返回 null', () {
      expect(clockToMinutes(''), isNull);
      expect(clockToMinutes('25:00'), isNull);
      expect(clockToMinutes('abc'), isNull);
    });
  });

  group('placeCourse（默认作息 1-10 节）', () {
    test('恰好两节连排 → 跨节次块（3-4）', () {
      final placed = placeCourse(
        course(DateTime(2026, 12, 14, 10, 5), DateTime(2026, 12, 14, 11, 40)),
        defaultMap,
      )!;
      expect(placed.startPeriod, 3);
      expect(placed.endPeriod, 4);
      expect(placed.span, 2);
    });

    test('整块上午（1-4）', () {
      final placed = placeCourse(
        course(DateTime(2026, 12, 14, 8, 20), DateTime(2026, 12, 14, 11, 40)),
        defaultMap,
      )!;
      expect(placed.startPeriod, 1);
      expect(placed.endPeriod, 4);
    });

    test('晚上单节（9）', () {
      final placed = placeCourse(
        course(DateTime(2026, 12, 14, 19, 0), DateTime(2026, 12, 14, 19, 50)),
        defaultMap,
      )!;
      expect(placed.startPeriod, 9);
      expect(placed.endPeriod, 9);
    });

    test('不齐节次的自定义日程吸附到覆盖区间（14:30-16:00 → 5-7）', () {
      final placed = placeCourse(
        course(DateTime(2026, 12, 14, 14, 30), DateTime(2026, 12, 14, 16, 0)),
        defaultMap,
      )!;
      expect(placed.startPeriod, 5);
      expect(placed.endPeriod, 7);
    });

    test('早于第一节的日程钳制到第 1 节', () {
      final placed = placeCourse(
        course(DateTime(2026, 12, 14, 6, 30), DateTime(2026, 12, 14, 7, 0)),
        defaultMap,
      )!;
      expect(placed.startPeriod, 1);
      expect(placed.endPeriod, 1);
    });

    test('空节次表返回 null', () {
      expect(
        placeCourse(
          course(DateTime(2026, 12, 14, 8, 20), DateTime(2026, 12, 14, 9, 5)),
          const {},
        ),
        isNull,
      );
    });
  });

  group('placeWeek 与行数', () {
    test('按星期几分组（下标 0 = 周一）', () {
      // 2026-12-14 是周一，2026-12-15 是周二
      final days = placeWeek([
        course(DateTime(2026, 12, 14, 8, 20), DateTime(2026, 12, 14, 9, 5)),
        course(DateTime(2026, 12, 15, 14, 0), DateTime(2026, 12, 15, 15, 35)),
      ], defaultMap);
      expect(days[0], hasLength(1));
      expect(days[0].first.startPeriod, 1);
      expect(days[1], hasLength(1));
      expect(days[1].first.startPeriod, 5);
      expect(days[2], isEmpty);
    });

    test('行数以默认作息 10 行打底、被课程撑高、上限 14', () {
      expect(rowCountFor(defaultMap, const []), 10);
      final placed = [
        placeCourse(
          course(DateTime(2026, 12, 14, 8, 20), DateTime(2026, 12, 14, 9, 5)),
          defaultMap,
        )!,
      ];
      expect(rowCountFor(defaultMap, placed), 10);
      // 构造延伸到第 12 节的课程
      final extended = {
        ...defaultMap,
        11: ('21:00', '21:45'),
        12: ('21:50', '22:35'),
      };
      final late = placeCourse(
        course(DateTime(2026, 12, 14, 21, 0), DateTime(2026, 12, 14, 22, 35)),
        extended,
      )!;
      expect(rowCountFor(extended, [late]), 12);
    });
  });
}
