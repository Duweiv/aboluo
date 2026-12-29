import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/models/extraction.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/app_database.dart';
import 'package:schedule_extract_app/services/course_store.dart';
import 'package:schedule_extract_app/services/local_schedule_store.dart';
import 'package:schedule_extract_app/services/local_settings_store.dart';
import 'package:schedule_extract_app/services/weeks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(AppDatabase.resetForTest);
  tearDownAll(AppDatabase.resetForTest);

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

    test('importCourses 缺时间的行跳过；未排地点照常导入', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = CourseStore();
      final periodMap = await LocalSettingsStore.resolvePeriodMap();

      final outcome = await store.importCourses(
        [
          const TimetableRowInput(
            title: '无时间课',
            weekday: 1,
            location: 'A301',
          ),
          TimetableRowInput(
            title: '无地点课',
            weekday: 1,
            weeksSpec: parseWeeks('1-2周'),
            startTime: '10:05',
            endTime: '11:40',
          ),
          TimetableRowInput(
            title: '未排地点课',
            weekday: 2,
            weeksSpec: parseWeeks('1-2周'),
            startTime: '14:00',
            endTime: '15:35',
            location: '未排地点',
          ),
        ],
        periodMap: periodMap,
      );
      // 只有缺时间的行被跳过；地点缺失/未排不拦导入
      expect(outcome.created, 2);
      expect(outcome.skipped, hasLength(1));
      expect(outcome.skipped.first.reason, contains('时间待确认'));

      final all = await store.getAll();
      final noLocation = all.firstWhere((c) => c.title == '无地点课');
      expect(noLocation.location, isNull);
      final unplaced = all.firstWhere((c) => c.title == '未排地点课');
      expect(unplaced.location, isNull);
    });

    test('importCourses 按课程导入且幂等（不再按周展开）', () async {
      SharedPreferences.setMockInitialValues(freshPrefs());
      final store = CourseStore();
      final periodMap = await LocalSettingsStore.resolvePeriodMap();

      final rows = [
        const TimetableRowInput(
          title: '高等数学',
          weekday: 1,
          startTime: '10:05',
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

      final outcome = await store.importCourses(
        rowsWithWeeks,
        periodMap: periodMap,
      );
      // 一门课只落一条，不再按周展开
      expect(outcome.occurrences, 1);
      expect(outcome.created, 1);
      expect(outcome.skipped, isEmpty);

      final all = await store.getAll();
      expect(all, hasLength(1));
      expect(all[0].title, '高等数学');
      expect(all[0].weekday, 1);
      expect(all[0].startPeriod, 3);
      expect(all[0].endPeriod, 4);
      expect(all[0].weeksSpec.weeks, [1, 2]);
      expect(all[0].location, '教学楼A301');
      expect(all[0].teacher, '张老师');

      // 再导入一次：算重复，不新增
      final again = await store.importCourses(
        rowsWithWeeks,
        periodMap: periodMap,
      );
      expect(again.created, 0);
      expect(again.duplicates, 1);
      expect(await store.getAll(), hasLength(1));
    });
  });
}
