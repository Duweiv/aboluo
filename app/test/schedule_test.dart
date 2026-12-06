import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/utils/constants.dart';
import 'package:schedule_extract_app/utils/formatters.dart';

void main() {
  group('Schedule 解析', () {
    test('解析后端返回的完整对象', () {
      final schedule = Schedule.fromJson({
        'id': 7,
        'title': '高等数学A',
        'type': 'course',
        'start_time': '2025-11-18T10:00:00',
        'end_time': '2025-11-18T11:40:00',
        'location': '教学楼A301',
        'notes': '第3-4节',
        'remind_enabled': true,
        'remind_minutes': 15,
        // 后端的计算字段，客户端应忽略
        'duration_minutes': 100,
        'type_label': '课程',
        'remind_at': '2025-11-18T09:45:00',
      });

      expect(schedule.id, 7);
      expect(schedule.type, ScheduleType.course);
      expect(schedule.durationMinutes, 100);
      expect(schedule.remindAt, DateTime(2025, 11, 18, 9, 45));
    });

    test('未知类型回退到 other', () {
      final schedule = Schedule.fromJson({
        'id': 1,
        'title': '随便一条',
        'type': 'meeting',
        'start_time': '2025-11-18T10:00:00',
        'end_time': '2025-11-18T11:00:00',
      });
      expect(schedule.type, ScheduleType.other);
    });

    test('type 缺失时也能解析', () {
      final schedule = Schedule.fromJson({
        'id': 2,
        'title': '无类型',
        'start_time': '2025-11-18T10:00:00',
        'end_time': '2025-11-18T11:00:00',
      });
      expect(schedule.type, ScheduleType.other);
    });
  });

  group('提交载荷', () {
    test('toPayload 不含计算字段', () {
      final schedule = Schedule.fromJson({
        'id': 3,
        'title': '操作系统作业3',
        'type': 'homework',
        'start_time': '2025-11-20T23:29:00',
        'end_time': '2025-11-20T23:59:00',
        'remind_enabled': true,
        'remind_minutes': 1440,
      });

      final payload = schedule.toPayload();
      expect(payload.keys.toSet(), {
        'title',
        'type',
        'start_time',
        'end_time',
        'location',
        'notes',
        'remind_enabled',
        'remind_minutes',
      });
      expect(payload['start_time'], '2025-11-20T23:29:00');
      expect(payload['type'], 'homework');
    });

    test('filterSchedulePayload 过滤掉后端禁止的字段', () {
      final filtered = filterSchedulePayload({
        'title': 'x',
        'duration_minutes': 30,
        'type_label': '课程',
        'remind_at': '2025-01-01T00:00:00',
        'type': 'task',
      });
      expect(filtered.keys.toSet(), {'title', 'type'});
    });
  });

  test('提醒时间计算', () {
    final schedule = Schedule.fromJson({
      'id': 4,
      'title': '组会',
      'type': 'activity',
      'start_time': '2025-11-21T14:00:00',
      'end_time': '2025-11-21T15:00:00',
      'remind_enabled': true,
      'remind_minutes': 60,
    });
    expect(schedule.remindAt, DateTime(2025, 11, 21, 13));

    final disabled = schedule.copyWith(remindEnabled: false);
    expect(disabled.remindAt, isNull);
  });

  group('格式化', () {
    test('时间与日期', () {
      final value = DateTime(2025, 11, 18, 8, 5);
      expect(Formatters.time(value), '08:05');
      expect(Formatters.isoDate(value), '2025-11-18');
      expect(Formatters.isoDateTime(value), '2025-11-18T08:05:00');
      expect(Formatters.weekday(value), '周二');
    });

    test('提醒提前量文案', () {
      expect(Formatters.leadTime(15), '提前 15 分钟');
      expect(Formatters.leadTime(60), '提前 1 小时');
      expect(Formatters.leadTime(1440), '提前 1 天');
    });

    test('相对日期', () {
      final now = DateTime.now();
      expect(Formatters.relativeDay(now), '今天');
      expect(Formatters.relativeDay(now.add(const Duration(days: 1))), '明天');
    });
  });
}