import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/models/extraction.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/local_schedule_store.dart';
import 'package:schedule_extract_app/services/weeks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 每个用例独立的 mock preferences
  Map<String, Object> freshPrefs() => <String, Object>{};

  group('LocalScheduleStore', () {
    test('create 自动分配自增 id 与时间戳', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();

      final created = await store.create(Schedule(
        id: 0,
        title: '高等数学',
        type: ScheduleType.course,
        startTime: DateTime(2026, 12, 7, 10),
        endTime: DateTime(2026, 12, 7, 11, 40),
      ));

      expect(created.id, 1);
      expect(created.createdAt, isNotNull);
      expect(created.updatedAt, isNotNull);

      final second = await store.create(Schedule(
        id: 0,
        title: '大学英语',
        type: ScheduleType.course,
        startTime: DateTime(2026, 12, 8, 8),
        endTime: DateTime(2026, 12, 8, 9, 40),
      ));
      expect(second.id, 2);
    });

    test('create 拒绝非法数据（结束早于开始）', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();

      expect(
        () => store.create(Schedule(
          id: 0,
          title: '非法日程',
          type: ScheduleType.task,
          startTime: DateTime(2026, 12, 7, 12),
          endTime: DateTime(2026, 12, 7, 10),
        )),
        throwsA(isA<FormatException>()),
      );
    });

    test('update / delete / bulkDelete', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();

      final created = await store.create(Schedule(
        id: 0,
        title: '原标题',
        type: ScheduleType.task,
        startTime: DateTime(2026, 12, 7, 10),
        endTime: DateTime(2026, 12, 7, 11),
      ));

      final updated = await store.update(created.copyWith(title: '新标题'));
      expect(updated.title, '新标题');

      final all = await store.getAll();
      expect(all.first.title, '新标题');

      final deleted = await store.bulkDelete([created.id]);
      expect(deleted, 1);
      expect(await store.getAll(), isEmpty);
    });

    test('bulkCreate 保存草稿并拒绝非法项', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();

      final drafts = [
        ScheduleDraft(
          title: '正常日程',
          type: ScheduleType.course,
          startTime: DateTime(2026, 12, 7, 10),
          endTime: DateTime(2026, 12, 7, 11, 40),
          extractedBy: 'heuristic',
          sourceSnippet: '高等数学 周一 3-4节',
        ),
        // 结束 <= 开始 → 拒绝
        ScheduleDraft(
          title: '非法日程',
          type: ScheduleType.task,
          startTime: DateTime(2026, 12, 7, 12),
          endTime: DateTime(2026, 12, 7, 10),
        ),
      ];

      final (created, errors) = await store.bulkCreate(drafts);
      expect(created, 1);
      expect(errors, hasLength(1));
      expect(errors.first, contains('非法日程'));
    });

    test('importDrafts 按 title + 开始时间幂等', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();

      final draft = ScheduleDraft(
        title: '高等数学',
        type: ScheduleType.course,
        startTime: DateTime(2026, 12, 7, 10),
        endTime: DateTime(2026, 12, 7, 11, 40),
        location: 'A301',
        extractedBy: 'timetable',
      );

      final first = await store.importDrafts([draft]);
      expect(first.created, 1);
      expect(first.duplicates, 0);

      final second = await store.importDrafts([draft]);
      expect(second.created, 0);
      expect(second.duplicates, 1);
      expect(await store.getAll(), hasLength(1));
    });

    test('importTimetableRows 缺锚点时整体跳过', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();

      final outcome = await store.importTimetableRows(
        [const TimetableRowInput(
          title: '高等数学',
          weekday: 1,
          startTime: '10:00',
          endTime: '11:40',
          location: 'A301',
        )],
        termStart: null,
      );
      expect(outcome.created, 0);
      expect(outcome.skipped, hasLength(1));
      expect(outcome.skipped.first.reason, contains('未配置第 1 周起始日期'));
    });

    test('importTimetableRows 缺时间/地点的行逐行跳过', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();
      final termStart = DateTime(2026, 3, 2);

      final outcome = await store.importTimetableRows(
        [
          const TimetableRowInput(
            title: '无时间课',
            weekday: 1,
            location: 'A301',
          ),
          const TimetableRowInput(
            title: '无地点课',
            weekday: 1,
            startTime: '10:00',
            endTime: '11:40',
          ),
          const TimetableRowInput(
            title: '未排地点课',
            weekday: 1,
            startTime: '10:00',
            endTime: '11:40',
            location: '未排地点',
          ),
        ],
        termStart: termStart,
      );
      expect(outcome.created, 0);
      expect(outcome.skipped, hasLength(3));
    });

    test('importTimetableRows 展开周次 × 星期 × 钟点且幂等', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = LocalScheduleStore();
      final termStart = DateTime(2026, 3, 2); // 周一

      final rows = [
        const TimetableRowInput(
          title: '高等数学',
          weekday: 1,
          startTime: '10:00',
          endTime: '11:40',
          location: '教学楼A301',
          teacher: '张老师',
        ),
      ];
      final rowsWithWeeks = rows
          .map((row) => TimetableRowInput(
                title: row.title,
                weekday: row.weekday,
                weeksSpec: parseWeeks('1-2周'),
                startTime: row.startTime,
                endTime: row.endTime,
                location: row.location,
                teacher: row.teacher,
              ))
          .toList();

      final outcome = await store.importTimetableRows(rowsWithWeeks, termStart: termStart);
      // 1-2 周 × 周一 → 2 条
      expect(outcome.occurrences, 2);
      expect(outcome.created, 2);
      expect(outcome.skipped, isEmpty);

      final all = await store.getAll();
      expect(all, hasLength(2));
      expect(all[0].startTime, DateTime(2026, 3, 2, 10, 0));
      expect(all[1].startTime, DateTime(2026, 3, 9, 10, 0));
      expect(all[0].location, '教学楼A301');
      expect(all[0].notes, contains('张老师'));

      // 再导入一次：全部算重复
      final again = await store.importTimetableRows(rowsWithWeeks, termStart: termStart);
      expect(again.created, 0);
      expect(again.duplicates, 2);
    });
  });
}
