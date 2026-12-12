import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/widgets/week_timetable.dart';

/// 本周周一（零点），课程数据都以它为锚点生成。
DateTime mondayOfThisWeek() {
  final now = DateTime.now();
  final date = DateTime(now.year, now.month, now.day);
  return date.subtract(Duration(days: date.weekday - 1));
}

Schedule course({
  required String title,
  required DateTime start,
  required DateTime end,
  String? location,
  int id = 1,
}) =>
    Schedule(
      id: id,
      title: title,
      type: ScheduleType.course,
      startTime: start,
      endTime: end,
      location: location,
    );

Future<void> pumpTimetable(WidgetTester tester, List<Schedule> schedules) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: WeekTimetable(schedules: schedules, onEdit: (_) {}),
        ),
      ),
    ),
  );
  // initState 异步加载节次对照（mock prefs 立即完成）
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('渲染课程块：课名、教室、节次行', (tester) async {
    final monday = mondayOfThisWeek();
    await pumpTimetable(tester, [
      course(
        title: '操作系统',
        start: DateTime(monday.year, monday.month, monday.day, 10, 5),
        end: DateTime(monday.year, monday.month, monday.day, 11, 40),
        location: '文宗楼1-106',
      ),
    ]);

    expect(find.text('操作系统'), findsOneWidget);
    expect(find.text('文宗楼1-106'), findsOneWidget);
    // 时间列显示默认作息的开始时刻
    expect(find.text('08:20'), findsOneWidget);
  });

  testWidgets('同一门课同名同色，不同课不同名才可能异色', (tester) async {
    expect(
      courseBlockColor('操作系统★'),
      courseBlockColor('操作系统'),
      reason: '装饰符不影响配色',
    );
    // 自算哈希应跨调用稳定
    expect(courseBlockColor('高等数学'), courseBlockColor('高等数学'));
    // 8 种色板内的颜色都在色板里
    expect(courseBlockPalette.contains(courseBlockColor('面向对象程序设计')), isTrue);
  });

  testWidgets('左右滑动切换周次：上一周/下一周的课程正确显示', (tester) async {
    final monday = mondayOfThisWeek();
    DateTime withTime(DateTime day, int hour, int minute) =>
        DateTime(day.year, day.month, day.day, hour, minute);
    await pumpTimetable(tester, [
      course(
        title: '本周课程',
        start: withTime(monday, 8, 20),
        end: withTime(monday, 9, 5),
      ),
      course(
        title: '下周课程',
        start: withTime(monday.add(const Duration(days: 7)), 8, 20),
        end: withTime(monday.add(const Duration(days: 7)), 9, 5),
      ),
    ]);

    expect(find.text('本周课程'), findsOneWidget);
    expect(find.text('下周课程'), findsNothing);

    // 左滑 → 下一周
    await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('本周课程'), findsNothing);
    expect(find.text('下周课程'), findsOneWidget);

    // 右滑 → 回到本周
    await tester.fling(find.byType(PageView), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('本周课程'), findsOneWidget);
    expect(find.text('下周课程'), findsNothing);
  });

  testWidgets('同一位置重叠 ≥3 门课折叠为「N 门课」', (tester) async {
    final monday = mondayOfThisWeek();
    DateTime withTime(DateTime day, int hour, int minute) =>
        DateTime(day.year, day.month, day.day, hour, minute);
    await pumpTimetable(tester, [
      for (var i = 0; i < 3; i++)
        course(
          title: '重叠课$i',
          start: withTime(monday, 8, 20),
          end: withTime(monday, 9, 5),
          id: i + 1,
        ),
    ]);

    expect(find.text('3 门课'), findsOneWidget);
    expect(find.text('重叠课0'), findsNothing);
  });

  testWidgets('点击课程块触发 onEdit', (tester) async {
    final monday = mondayOfThisWeek();
    var edited = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: WeekTimetable(
              schedules: [
                course(
                  title: '操作系统',
                  start: DateTime(monday.year, monday.month, monday.day, 10, 5),
                  end: DateTime(monday.year, monday.month, monday.day, 11, 40),
                ),
              ],
              onEdit: (_) => edited++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('操作系统'));
    expect(edited, 1);
  });
}
