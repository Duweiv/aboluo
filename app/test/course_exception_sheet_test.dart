import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/models/course.dart';
import 'package:schedule_extract_app/models/course_exception.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/services/weeks.dart';
import 'package:schedule_extract_app/theme/app_theme.dart';
import 'package:schedule_extract_app/widgets/course_exception_sheet.dart';

const _periodMap = {
  1: ('08:20', '09:05'),
  2: ('09:10', '09:55'),
  3: ('10:05', '10:50'),
  4: ('10:55', '11:40'),
};

void main() {
  CourseException? result;

  Future<void> open(
    WidgetTester tester, {
    CourseException? existing,
    bool makeupOnly = false,
    Map<int, (String, String)> periods = _periodMap,
    List<Schedule> Function(CourseException)? conflicts,
    Size size = const Size(360, 780),
  }) async {
    result = null;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(builder: (context) {
          return TextButton(
            onPressed: () async {
              result = await CourseExceptionSheet.show(
                context,
                course: const Course(
                  id: 10,
                  title: '操作系统',
                  weekday: 3,
                  startPeriod: 1,
                  endPeriod: 2,
                  weeksSpec: WeekSpec(weeks: [1, 3]),
                  location: '理科楼 201',
                ),
                sourceWeek: 1,
                termStart: DateTime(2026, 3, 2),
                periodMap: periods,
                existing: existing,
                makeupOnly: makeupOnly,
                findConflicts: conflicts ?? (_) => [],
              );
            },
            child: const Text('打开'),
          );
        }),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String key, String value) async {
    final picker = find.byKey(ValueKey(key));
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text(value).last);
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('跨周调课保留原周次，按起始节推算连堂节数并展示冲突', (tester) async {
    await open(tester, conflicts: (draft) {
      if (draft.startPeriod != 3) return [];
      return [
        Schedule(
          id: 20,
          title: '体育课',
          type: ScheduleType.course,
          startTime: DateTime(2026, 3, 13, 10),
          endTime: DateTime(2026, 3, 13, 11),
        ),
      ];
    });
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await choose(tester, '目标周次', '第2周');
    await choose(tester, '星期', '周五  3/13');
    await choose(tester, '起始节', '第3节  10:05');
    await tester.enterText(find.byType(TextFormField), ' 博学楼 302 ');
    await tester.pumpAndSettle();
    expect(find.textContaining('10:05–11:40 · 博学楼 302'), findsOneWidget);
    expect(find.textContaining('体育课'), findsOneWidget);
    expect(find.textContaining('时间冲突'), findsOneWidget);
    await submit(tester, '仍要调课');
    expect(result!.kind, CourseExceptionKind.move);
    expect(result!.courseId, 10);
    expect(result!.sourceWeek, 1);
    expect(result!.targetWeek, 2);
    expect(result!.weekday, 5);
    expect(result!.startPeriod, 3);
    expect(result!.endPeriod, 4);
    expect(result!.location, '博学楼 302');
  });

  testWidgets('仅改教室也可调课，小屏键盘下可滚动提交', (tester) async {
    await open(tester, size: const Size(320, 560));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextFormField));
    await tester.enterText(find.byType(TextFormField), 'B302');
    await tester.pumpAndSettle();
    await submit(tester, '确认调课');
    expect(result!.location, 'B302');
    expect(result!.targetWeek, 1);
    expect(result!.weekday, 3);
    expect(result!.kind, CourseExceptionKind.move);
  });

  testWidgets('调课改为停课不携带新时间地点，保留原记录编号', (tester) async {
    await open(tester,
        existing: const CourseException(
          id: 7,
          courseId: 10,
          sourceWeek: 1,
          kind: CourseExceptionKind.move,
          targetWeek: 2,
          weekday: 4,
          startPeriod: 3,
          endPeriod: 4,
          location: '新教室',
        ));
    expect(find.text('补课'), findsNothing);
    expect(find.textContaining('第2周 周四'), findsOneWidget);
    await tester.tap(find.text('停课'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    await submit(tester, '确认停课');
    expect(result!.id, 7);
    expect(result!.kind, CourseExceptionKind.cancel);
    expect(result!.targetWeek, isNull);
    expect(result!.weekday, isNull);
    expect(result!.startPeriod, isNull);
    expect(result!.endPeriod, isNull);
    expect(result!.location, isNull);
  });

  testWidgets('独立补课只能编辑补课，留空沿用原教室', (tester) async {
    await open(tester, makeupOnly: true);
    expect(find.text('调课'), findsNothing);
    expect(find.text('停课'), findsNothing);
    await choose(tester, '星期', '周四  3/5');
    await submit(tester, '确认补课');
    expect(result!.kind, CourseExceptionKind.makeup);
    expect(result!.weekday, 4);
    expect(result!.location, isNull);
  });

  testWidgets('空节次表不能提交调课，仍可单次停课', (tester) async {
    await open(tester, periods: {}, conflicts: (_) => fail('不能查询无效草稿'));
    expect(find.text('请选择已设置时间的起止节次'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.text('停课'));
    await tester.pumpAndSettle();
    await submit(tester, '确认停课');
    expect(result!.kind, CourseExceptionKind.cancel);
  });
}
