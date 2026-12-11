import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/services/timetable_core.dart';

/// 构造一行表头片段（星期一…星期日的 x 坐标 100..700）
List<PdfFragment> headerRow(double y) => [
      for (var index = 0; index < 7; index++)
        PdfFragment(y: y, x: 100.0 + index * 100, text: kWeekdayLabels[index + 1]!),
    ];

void main() {
  group('splitCourses', () {
    test('单门课：名称 + 节次 + 详情', () {
      final text = '高等数学 (3-4节)1-16周/校区:主/场地:A301/教师:张三/学分:4.0';
      final slices = splitCourses(text);
      expect(slices, hasLength(1));
      expect(slices.first.$1, '高等数学');
      expect(slices.first.$2, 3);
      expect(slices.first.$3, 4);
      expect(slices.first.$4, contains('1-16周'));
    });

    test('两门课连续排列', () {
      final text = '高等数学 (3-4节)1-16周/场地:A301/学分:4.0'
          '大学英语 (1-2节)2-16周/场地:B102/学分:3.0';
      final slices = splitCourses(text);
      expect(slices, hasLength(2));
      expect(slices[0].$1, '高等数学');
      expect(slices[1].$1, '大学英语');
    });
  });

  group('parseTimetableFragments', () {
    test('两列两门课 + 节次对照补时间', () {
      final pages = [
        [
          ...headerRow(700),
          PdfFragment(y: 600, x: 110, text: '高等数学'),
          PdfFragment(y: 580, x: 105, text: '(3-4节)'),
          PdfFragment(y: 560, x: 108, text: '1-16周/场地:教学楼A301/教师:张三/学分:4.0'),
          PdfFragment(y: 400, x: 310, text: '大学英语'),
          PdfFragment(y: 380, x: 305, text: '(1-2节)'),
          PdfFragment(y: 360, x: 308, text: '2-16周/场地:文科楼B102/学分:3.0'),
          // 页面标题行（比表头更高）
          PdfFragment(y: 750, x: 300, text: '2026-2027学年第一学期'),
        ],
      ];

      final parse = parseTimetableFragments(pages, {
        1: ('08:00', '08:45'),
        2: ('08:55', '09:40'),
        3: ('10:00', '10:45'),
        4: ('10:55', '11:40'),
      });

      expect(parse.warnings.where((w) => w.contains('表头')), isEmpty);
      expect(parse.rows, hasLength(2));

      final math = parse.rows[0];
      expect(math.title, '高等数学');
      expect(math.weekday, 1);
      expect(math.periodStart, 3);
      expect(math.periodEnd, 4);
      expect(math.startTime, '10:00');
      expect(math.endTime, '11:40');
      expect(math.location, '教学楼A301');
      expect(math.teacher, '张三');
      expect(math.weekStart, 1);
      expect(math.weekEnd, 16);
      expect(math.pending.contains('start_time'), isFalse);

      final english = parse.rows[1];
      expect(english.weekday, 3);
      expect(english.startTime, '08:00');
      expect(english.endTime, '09:40');
    });

    test('无节次对照表时时间待确认，不猜', () {
      final pages = [
        [
          ...headerRow(700),
          PdfFragment(y: 600, x: 110, text: '高等数学'),
          PdfFragment(y: 580, x: 105, text: '(3-4节)'),
          PdfFragment(y: 560, x: 108, text: '1-16周/场地:A301/学分:4.0'),
        ],
      ];
      final parse = parseTimetableFragments(pages, {});
      expect(parse.rows, hasLength(1));
      expect(parse.rows.first.startTime, isNull);
      expect(parse.rows.first.endTime, isNull);
      expect(parse.rows.first.pending, contains('start_time'));
      expect(parse.rows.first.pending, contains('end_time'));
      expect(parse.warnings.any((w) => w.contains('待确认')), isTrue);
    });

    test('缺地点/教师的行标记 pending', () {
      final pages = [
        [
          ...headerRow(700),
          PdfFragment(y: 600, x: 110, text: '形势与政策'),
          PdfFragment(y: 580, x: 105, text: '(1-2节)'),
          PdfFragment(y: 560, x: 108, text: '6-9周/学分:1.0'),
        ],
      ];
      final parse = parseTimetableFragments(pages, {1: ('08:00', '08:45'), 2: ('08:55', '09:40')});
      expect(parse.rows, hasLength(1));
      expect(parse.rows.first.pending, contains('location'));
      expect(parse.rows.first.pending, contains('teacher'));
    });

    test('没有表头时给出警告', () {
      final parse = parseTimetableFragments([
        [PdfFragment(y: 600, x: 110, text: '随便什么内容')],
      ], {});
      expect(parse.rows, isEmpty);
      expect(parse.warnings.any((w) => w.contains('表头')), isTrue);
    });

    test('左侧说明区"其他课程"单独成行', () {
      final pages = [
        [
          ...headerRow(700),
          PdfFragment(y: 100, x: 30, text: '其他课程：形势与政策(3)★崔德华(共4周)/6-9周'),
          PdfFragment(y: 600, x: 110, text: '高等数学'),
          PdfFragment(y: 580, x: 105, text: '(3-4节)'),
          PdfFragment(y: 560, x: 108, text: '1-16周/场地:A301/学分:4.0'),
        ],
      ];
      final parse = parseTimetableFragments(pages, {});
      // "其他课程"标题会保留括号注记（与后端一致）
      expect(parse.rows.where((row) => row.title == '形势与政策(3)'), hasLength(1));
      final free = parse.rows.firstWhere((row) => row.title == '形势与政策(3)');
      expect(free.weekday, isNull);
      expect(free.pending, contains('weekday'));
    });

    test('跨页续排的课程能接上', () {
      final pages = [
        [
          ...headerRow(700),
          PdfFragment(y: 200, x: 110, text: '高等数学'),
          PdfFragment(y: 180, x: 105, text: '(3-4节)'),
          PdfFragment(y: 160, x: 108, text: '1-16周/场地:'),
        ],
        [
          ...headerRow(700),
          PdfFragment(y: 600, x: 112, text: '教学楼A301/学分:4.0'),
        ],
      ];
      final parse = parseTimetableFragments(pages, {});
      expect(parse.rows, hasLength(1));
      expect(parse.rows.first.location, '教学楼A301');
    });

    test('页面旋转 90°（表头纵向排布）时结果与常规朝向一致', () {
      // 把常规片段按 /Rotate 90 的显示坐标改写：x' = 800 - y，y' = x
      List<PdfFragment> rotate90(List<PdfFragment> normal) => [
            for (final f in normal) PdfFragment(y: f.x, x: 800 - f.y, text: f.text),
          ];
      final normal = <PdfFragment>[
        ...headerRow(700),
        PdfFragment(y: 600, x: 110, text: '高等数学'),
        PdfFragment(y: 580, x: 105, text: '(3-4节)'),
        PdfFragment(y: 560, x: 108, text: '1-16周/场地:教学楼A301/教师:张三/学分:4.0'),
        PdfFragment(y: 400, x: 310, text: '大学英语'),
        PdfFragment(y: 380, x: 305, text: '(1-2节)'),
        PdfFragment(y: 360, x: 308, text: '2-16周/场地:文科楼B102/学分:3.0'),
        PdfFragment(y: 750, x: 300, text: '2026-2027学年第一学期'),
        PdfFragment(y: 100, x: 30, text: '其他课程：形势与政策(3)★崔德华(共4周)/6-9周'),
      ];
      final periodMap = {
        1: ('08:00', '08:45'),
        2: ('08:55', '09:40'),
        3: ('10:00', '10:45'),
        4: ('10:55', '11:40'),
      };

      final rotated = parseTimetableFragments([rotate90(normal)], periodMap);
      final baseline = parseTimetableFragments([normal], periodMap);

      expect(rotated.warnings.any((w) => w.contains('表头')), isFalse);
      expect(rotated.rows.map((row) => row.dedupeKey()).toList(),
          baseline.rows.map((row) => row.dedupeKey()).toList());
      expect(rotated.rows, hasLength(3));

      final math = rotated.rows.first;
      expect(math.title, '高等数学');
      expect(math.weekday, 1);
      expect(math.periodStart, 3);
      expect(math.periodEnd, 4);
      expect(math.startTime, '10:00');
      expect(math.endTime, '11:40');
      expect(math.location, '教学楼A301');
      expect(math.teacher, '张三');

      final english = rotated.rows[1];
      expect(english.title, '大学英语');
      expect(english.weekday, 3);
      expect(english.periodStart, 1);
      expect(english.periodEnd, 2);
      expect(english.location, '文科楼B102');
    });

    test('反向旋转（星期列自右向左）时星期以表头文字为准', () {
      // 另一个旋转方向：x' = y，y' = 800 - x。星期日排在最左，正文位于表头的另一侧
      List<PdfFragment> rotateBack(List<PdfFragment> normal) => [
            for (final f in normal) PdfFragment(y: 800 - f.x, x: f.y, text: f.text),
          ];
      final normal = <PdfFragment>[
        ...headerRow(700),
        PdfFragment(y: 600, x: 110, text: '高等数学'),
        PdfFragment(y: 580, x: 105, text: '(3-4节)'),
        PdfFragment(y: 560, x: 108, text: '1-16周/场地:教学楼A301/学分:4.0'),
        PdfFragment(y: 400, x: 310, text: '大学英语'),
        PdfFragment(y: 380, x: 305, text: '(1-2节)'),
        PdfFragment(y: 360, x: 308, text: '2-16周/场地:文科楼B102/学分:3.0'),
        PdfFragment(y: 750, x: 300, text: '2026-2027学年第一学期'),
      ];
      final parse = parseTimetableFragments([rotateBack(normal)], {});
      expect(parse.rows, hasLength(2));
      final math = parse.rows.first;
      expect(math.title, '高等数学');
      expect(math.weekday, 1);
      expect(math.periodStart, 3);
      expect(math.periodEnd, 4);
      expect(math.location, '教学楼A301');
      final english = parse.rows[1];
      expect(english.title, '大学英语');
      expect(english.weekday, 3);
      expect(english.location, '文科楼B102');
    });

    test('常规朝向的页面不会被轴归一化改动', () {
      final pages = [
        [
          ...headerRow(700),
          PdfFragment(y: 600, x: 110, text: '高等数学'),
          PdfFragment(y: 580, x: 105, text: '(3-4节)'),
          PdfFragment(y: 560, x: 108, text: '1-16周/场地:A301/学分:4.0'),
        ],
      ];
      expect(identical(normalizeAxes(pages), pages), isTrue);
    });
  });

  group('columnBounds / columnOf', () {
    test('中心点 → 分界线', () {
      final bounds = columnBounds([100, 200, 300]);
      expect(bounds.length, 4);
      expect(bounds[0], closeTo(50, 0.001));
      expect(bounds[1], closeTo(150, 0.001));
      expect(columnOf(120, bounds, 3), 0);
      expect(columnOf(160, bounds, 3), 1);
      expect(columnOf(350, bounds, 3), 2);
    });
  });

  group('parseFreeCourse', () {
    test('解析教师与周次', () {
      final row = parseFreeCourse('其他课程：形势与政策(3)★崔德华(共4周)/6-9周');
      expect(row, isNotNull);
      expect(row!.title, '形势与政策(3)');
      expect(row.teacher, '崔德华');
      expect(row.weekStart, 6);
      expect(row.weekEnd, 9);
      expect(row.pending, contains('weekday'));
    });
  });
}
