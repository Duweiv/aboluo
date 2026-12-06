import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/services/weeks.dart';

void main() {
  group('parseWeeks', () {
    test('连续区间 1-16周', () {
      final spec = parseWeeks('1-16周');
      expect(spec.weeks, List.generate(16, (i) => i + 1));
      expect(spec.parity, 'all');
      expect(spec.label(), '第1-16周');
    });

    test('指定周 1,3,5周', () {
      final spec = parseWeeks('1,3,5周');
      expect(spec.weeks, [1, 3, 5]);
      expect(spec.label(), '第1,3,5周');
    });

    test('双周 2-16双周', () {
      final spec = parseWeeks('2-16双周');
      expect(spec.weeks, [2, 4, 6, 8, 10, 12, 14, 16]);
      expect(spec.parity, 'even');
      expect(spec.label(), '第2-16周(双)');
    });

    test('单周括号形式 6-10周(双)', () {
      final spec = parseWeeks('6-10周(双)');
      expect(spec.weeks, [6, 8, 10]);
      expect(spec.parity, 'even');
    });

    test('全角与连接符归一化', () {
      final spec = parseWeeks('１－１６周');
      expect(spec.weeks, List.generate(16, (i) => i + 1));
    });

    test('带"第"字 6-10周(双)', () {
      final spec = parseWeeks('第1-16周');
      expect(spec.weeks.length, 16);
    });

    test('只有单/双周没有数字时为空', () {
      final spec = parseWeeks('单周');
      expect(spec.isEmpty, isTrue);
      expect(spec.parity, 'odd');
    });

    test('无法识别返回空 spec', () {
      expect(parseWeeks('').isEmpty, isTrue);
      expect(parseWeeks(null).isEmpty, isTrue);
      expect(parseWeeks('没有周次').isEmpty, isTrue);
    });

    test('超出 30 周的数字被过滤', () {
      final spec = parseWeeks('1-40周');
      expect(spec.weeks.last, 30);
    });
  });

  group('expandDates', () {
    final termStart = DateTime(2026, 3, 2); // 周一

    test('周次 + 星期 → 具体日期', () {
      final spec = parseWeeks('1-2周');
      final (days, warning) = expandDates(spec, termStart, 1);
      expect(warning, isNull);
      expect(days, [DateTime(2026, 3, 2), DateTime(2026, 3, 9)]);
    });

    test('星期 7 = 周日', () {
      final spec = parseWeeks('1周');
      final (days, _) = expandDates(spec, termStart, 7);
      expect(days, [DateTime(2026, 3, 8)]);
    });

    test('未配置锚点时不猜日期', () {
      final spec = parseWeeks('1-16周');
      final (days, warning) = expandDates(spec, null, 1);
      expect(days, isEmpty);
      expect(warning, contains('未配置第 1 周起始日期'));
    });

    test('缺星期时不猜日期', () {
      final spec = parseWeeks('1-16周');
      final (days, warning) = expandDates(spec, termStart, null);
      expect(days, isEmpty);
      expect(warning, isNotNull);
    });
  });

  test('combineDateTime 合成朴素时间', () {
    final value = combineDateTime(DateTime(2026, 3, 2), '10:00');
    expect(value, DateTime(2026, 3, 2, 10, 0));
  });
}
