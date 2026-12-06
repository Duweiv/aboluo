import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/ics_builder.dart';

Schedule _sample({
  int id = 1,
  String title = '高等数学',
  bool remind = true,
  int remindMinutes = 15,
}) {
  return Schedule(
    id: id,
    title: title,
    type: ScheduleType.course,
    startTime: DateTime(2026, 12, 7, 10, 0),
    endTime: DateTime(2026, 12, 7, 11, 40),
    location: '教学楼A301',
    notes: '第3-4节',
    remindEnabled: remind,
    remindMinutes: remindMinutes,
    extractedBy: 'manual',
    createdAt: DateTime(2026, 12, 6, 12, 0),
    updatedAt: DateTime(2026, 12, 6, 12, 0),
  );
}

void main() {
  group('escapeText', () {
    test('转义反斜杠、分号、逗号与换行', () {
      expect(escapeText(r'a\b;c,d'), r'a\\b\;c\,d');
      expect(escapeText('a\nb'), r'a\nb');
      expect(escapeText('a\r\nb'), r'a\nb');
    });
  });

  group('foldLine', () {
    test('短行不折', () {
      expect(foldLine('SUMMARY:hello'), 'SUMMARY:hello');
    });

    test('长中文行按字节折行且续行以空格开头', () {
      final line = 'DESCRIPTION:${'课' * 40}';
      // 40 个汉字 = 120 字节 > 75
      final folded = foldLine(line);
      final lines = folded.split('\r\n ');
      expect(lines.length, greaterThan(1));
      expect(lines.first.length, lessThan(40));
      // 折行还原后与原行一致（续行去掉一个前导空格）
      expect(folded.replaceAll('\r\n ', ''), line);
    });
  });

  group('buildCalendar', () {
    test('包含 VEVENT / VALARM / 时区声明', () {
      final ics = buildCalendar([_sample()], calendarName: '我的日程');
      expect(ics.startsWith('BEGIN:VCALENDAR\r\n'), isTrue);
      expect(ics.endsWith('\r\n'), isTrue);
      expect(ics, contains('VERSION:2.0'));
      expect(ics, contains('X-WR-TIMEZONE:Asia/Shanghai'));
      expect(ics, contains('BEGIN:VEVENT'));
      expect(ics, contains('DTSTART:20261207T100000'));
      expect(ics, contains('DTEND:20261207T114000'));
      expect(ics, contains('SUMMARY:高等数学'));
      expect(ics, contains('LOCATION:教学楼A301'));
      expect(ics, contains('BEGIN:VALARM'));
      expect(ics, contains('TRIGGER:-PT15M'));
      expect(ics, contains('END:VALARM'));
      expect(ics, contains('END:VEVENT'));
      expect(ics, contains('END:VCALENDAR'));
    });

    test('关闭提醒时没有 VALARM', () {
      final ics = buildCalendar([_sample(remind: false)]);
      expect(ics.contains('BEGIN:VALARM'), isFalse);
    });

    test('长提醒提前量生成 -P1D', () {
      final ics = buildCalendar([_sample(remindMinutes: 1440)]);
      expect(ics, contains('TRIGGER:-P1D'));
    });

    test('UID 稳定（重复导出一致）', () {
      final a = buildCalendar([_sample()]);
      final b = buildCalendar([_sample()]);
      final uidA = RegExp(r'UID:(.+)').firstMatch(a)!.group(1);
      final uidB = RegExp(r'UID:(.+)').firstMatch(b)!.group(1);
      expect(uidA, uidB);
      expect(uidA, contains('schedule-1-'));
    });

    test('每行不超过 75 字节', () {
      final ics = buildCalendar([
        _sample(title: '一个特别特别特别长的课程名称' * 10),
      ]);
      for (final line in ics.split('\r\n')) {
        expect(utf8Bytes(line).length, lessThanOrEqualTo(75), reason: line);
      }
    });

    test('多条日程', () {
      final ics = buildCalendar([_sample(id: 1), _sample(id: 2)]);
      expect('BEGIN:VEVENT'.allMatches(ics).length, 2);
    });
  });

  test('buildCalendarBytes 返回 UTF-8 字节', () {
    final bytes = buildCalendarBytes([_sample()]);
    expect(bytes.length, greaterThan(0));
    // 首行 BEGIN:VCALENDAR
    expect(bytes.take(7).toList(), 'BEGIN:V'.codeUnits);
  });
}
