import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/models/course.dart';
import 'package:schedule_extract_app/models/course_exception.dart';
import 'package:schedule_extract_app/models/schedule.dart';
import 'package:schedule_extract_app/screens/calendar_screen.dart';
import 'package:schedule_extract_app/screens/timetable_screen.dart';
import 'package:schedule_extract_app/services/course_expansion.dart';
import 'package:schedule_extract_app/services/local_schedule_store.dart';
import 'package:schedule_extract_app/services/course_store.dart';
import 'package:schedule_extract_app/services/weeks.dart';
import 'package:schedule_extract_app/widgets/course_form_sheet.dart';
import 'package:schedule_extract_app/services/local_settings_store.dart';
import 'package:schedule_extract_app/theme/app_theme.dart';
import 'package:schedule_extract_app/theme/course_colors.dart';
import 'package:schedule_extract_app/widgets/month_grid.dart';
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
  final periodMap = await LocalSettingsStore.resolvePeriodMap();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: WeekTimetable(
            schedules: schedules,
            termStart: null,
            periodMap: periodMap,
            onEdit: (_) {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('跨周调课和补课按实际日期跳转，窄屏点击保留原课次', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final monday = mondayOfThisWeek();
    final periods = await LocalSettingsStore.resolvePeriodMap();
    final instances = expandCoursesForTerm(
      const [
        Course(
          id: 5,
          title: '操作系统',
          weekday: 1,
          startPeriod: 1,
          endPeriod: 2,
          weeksSpec: WeekSpec(weeks: [1]),
        ),
      ],
      monday,
      periods,
      exceptions: const [
        CourseException(
          id: 11,
          courseId: 5,
          sourceWeek: 1,
          kind: CourseExceptionKind.move,
          targetWeek: 2,
          weekday: 3,
          startPeriod: 1,
          endPeriod: 1,
          location: '文渊楼 C 座 129',
        ),
        CourseException(
          id: 12,
          courseId: 5,
          sourceWeek: 1,
          kind: CourseExceptionKind.makeup,
          targetWeek: 2,
          weekday: 5,
          startPeriod: 3,
          endPeriod: 4,
        ),
      ],
    );
    final key = GlobalKey<WeekTimetableState>();
    final edits = <Schedule>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WeekTimetable(
            key: key,
            termStart: monday,
            periodMap: periods,
            schedules: const [],
            courseOccurrences: instances,
            onEdit: edits.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('操作系统'), findsNothing);
    key.currentState!.showWeekWithCourses();
    await tester.pumpAndSettle();
    expect(find.text('操作系统'), findsNWidgets(2));
    await tester.tap(find.text('调课'));
    await tester.tap(find.text('补课'));
    await tester.pumpAndSettle();
    expect(edits.map((item) => item.courseException?.id), [11, 12]);
    expect(edits.first.courseSourceWeek, 1);
    expect(edits.first.startTime.weekday, DateTime.wednesday);
    expect(edits.last.startTime.weekday, DateTime.friday);
    expect(tester.takeException(), isNull);
  });

  testWidgets('折叠列表点击补课，按实例回传同名同时间的记录', (tester) async {
    final monday = mondayOfThisWeek();
    final periods = await LocalSettingsStore.resolvePeriodMap();
    final start = monday.add(const Duration(hours: 8, minutes: 20));
    final makeup = Schedule(
      id: -1,
      title: '高等数学',
      type: ScheduleType.course,
      startTime: start,
      endTime: start.add(const Duration(minutes: 45)),
      courseSourceWeek: 1,
      courseException: const CourseException(
        id: 7,
        kind: CourseExceptionKind.makeup,
        courseId: 1,
        sourceWeek: 1,
        targetWeek: 1,
        weekday: 1,
        startPeriod: 1,
        endPeriod: 1,
      ),
    );
    Schedule? edited;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WeekTimetable(
            termStart: monday,
            periodMap: periods,
            schedules: [
              for (final id in [1, 2])
                course(
                  id: id,
                  title: makeup.title,
                  start: start,
                  end: makeup.endTime,
                ),
            ],
            courseOccurrences: [makeup],
            onEdit: (item) => edited = item,
          ),
        ),
      ),
    );
    await tester.tap(find.text('3 门课'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('补课'));
    await tester.pumpAndSettle();
    expect(edited, same(makeup));
  });

  testWidgets('月历窄屏显示调课标签，点按回传完整实例', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 8, 20);
    final instance = Schedule(
      id: -1,
      title: '计算机组成原理',
      type: ScheduleType.course,
      location: '长清湖校区文渊楼 C 座 129',
      startTime: start,
      endTime: start.add(const Duration(minutes: 45)),
      courseSourceWeek: 2,
      courseException: CourseException(
        id: 4,
        courseId: 1,
        sourceWeek: 2,
        kind: CourseExceptionKind.move,
        targetWeek: 1,
        weekday: now.weekday,
        startPeriod: 1,
        endPeriod: 1,
      ),
    );
    Schedule? edited;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: CalendarScreen(
            schedules: [instance],
            courseColor: courseBlockColor,
            onEdit: (item) => edited = item,
            onRefresh: () async {},
            onAddSchedule: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('调课'));
    await tester.tap(find.text('调课'));
    expect(edited, same(instance));
    expect(tester.takeException(), isNull);
  });

  testWidgets('空节次首次点击显示虚线加号，换格后再点边缘打开添加菜单', (tester) async {
    final periods = await LocalSettingsStore.resolvePeriodMap();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimetableScreen(
            schedules: const [],
            courseOccurrences: const [],
            termStart: mondayOfThisWeek(),
            periodMap: periods,
            courseColor: courseBlockColor,
            onEdit: (_) {},
            store: LocalScheduleStore(),
            courseStore: CourseStore(),
            onSaved: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final y = tester.getCenter(find.text('08:20')).dy;
    final monday = tester.getCenter(find.text('一')).dx;
    final tuesday = tester.getCenter(find.text('二')).dx;
    await tester.tapAt(Offset(monday, y));
    await tester.pumpAndSettle();

    final plus = find.byIcon(Icons.add);
    expect(tester.widget<Icon>(plus).color, const Color(0xFF9CA2A6));
    expect(find.text('新建课程'), findsNothing);
    final fill = find.byKey(const ValueKey('timetable-add-slot'));
    expect(tester.widget<CustomPaint>(fill).painter, isNotNull);
    expect(tester.getSize(fill).height, WeekTimetableState.rowHeight);
    expect(tester.getSize(fill).width, closeTo(tuesday - monday, 0.01));
    expect(tester.getCenter(plus), tester.getCenter(fill));

    await tester.tapAt(Offset(tuesday, y));
    await tester.pumpAndSettle();
    expect(tester.getCenter(plus).dx, closeTo(tuesday, 0.01));
    await tester.tapAt(tester.getRect(fill).centerRight - const Offset(3, 0));
    await tester.pumpAndSettle();
    expect(plus, findsNothing);
    expect(find.text('新建课程'), findsOneWidget);
    expect(find.text('新建日程'), findsOneWidget);
  });

  testWidgets('窄屏编辑课程的节次下拉可展开且不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final periods = await LocalSettingsStore.resolvePeriodMap();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CourseFormSheet(
            store: CourseStore(),
            periodMap: periods,
            course: const Course(
              id: 1,
              title: '操作系统',
              weekday: DateTime.monday,
              startPeriod: 9,
              endPeriod: 10,
              weeksSpec: WeekSpec(),
            ),
          ),
        ),
      ),
    );
    final startField = find.widgetWithText(DropdownButtonFormField<int>, '起始节');
    final endField = find.widgetWithText(DropdownButtonFormField<int>, '结束节');
    expect(startField, findsOneWidget);
    expect(endField, findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(endField);
    await tester.tap(endField);
    await tester.pumpAndSettle();
    expect(find.text('第10节 20:00-20:50').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('今天的课程按起止时间显示圆点和淡化，课名居中且无竖条', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final start = DateTime(2026, 12, 14, 8, 20);
    var now = start.subtract(const Duration(minutes: 1));
    const title = '计算机组成原理';
    final periods = await LocalSettingsStore.resolvePeriodMap();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WeekTimetable(
            schedules: [
              course(
                title: title,
                start: start,
                end: start.add(const Duration(minutes: 95)),
                location: '文渊楼 C 座 129',
              ),
            ],
            termStart: start,
            periodMap: periods,
            onEdit: (_) {},
            now: () => now,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final label = find.text(title);
    final titleText = find.descendant(of: label, matching: find.byType(RichText));
    expect(tester.renderObject<RenderParagraph>(titleText).didExceedMaxLines, isFalse);
    expect(tester.widget<Text>(label).style?.fontSize, 12);
    final building = tester.widget<Text>(find.text('文渊楼'));
    final room = tester.widget<Text>(find.text('C129'));
    expect(room.style, building.style);
    expect(room.style?.fontWeight, FontWeight.w400);
    expect(room.style?.color?.a, closeTo(0.7, 0.01));
    expect(tester.getTopLeft(find.text('文渊楼')).dy -
        tester.getBottomLeft(label).dy, closeTo(9, 0.01));

    expect(find.byKey(const ValueKey('course-accent')), findsNothing);
    expect(tester.widget<Text>(label).textAlign, TextAlign.center);
    final card = find.ancestor(of: label, matching: find.byType(Container)).first;
    for (final minute in [-1, 0, 95]) {
      now = start.add(Duration(minutes: minute));
      await tester.pump(const Duration(minutes: 1));
      final box = tester.widget<Container>(card).decoration as BoxDecoration;
      expect(box.color, courseBlockColor(title));
      expect(box.borderRadius, BorderRadius.circular(7));
      final fade = find.ancestor(of: label, matching: find.byType(Opacity)).first;
      expect(tester.widget<Opacity>(fade).opacity, minute == 95 ? 0.76 : 1.0);
      final dot = find.byKey(const ValueKey('course-ongoing-dot'));
      expect(dot, minute == 0 ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('今天的时间线跨分钟移动并在课前课后保留', (tester) async {
    var now = DateTime(2026, 12, 14, 8, 19);
    final periods = await LocalSettingsStore.resolvePeriodMap();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: WeekTimetable(
              schedules: const [],
              termStart: now,
              periodMap: periods,
              onEdit: (_) {},
              now: () => now,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final todayColumn = find.byKey(const ValueKey('timetable-today-column'));
    final column = tester.getRect(todayColumn);
    expect(column.center.dx, closeTo(tester.getCenter(find.text('一')).dx, 0.01));
    expect(column.top, lessThan(tester.getCenter(find.text('一')).dy));
    expect(column.bottom, greaterThan(tester.getCenter(find.text('20:50')).dy));
    final line = find.byKey(const ValueKey('timetable-now-line'));
    expect(line, findsOneWidget);
    final top = tester.getTopLeft(line).dy;

    now = DateTime(2026, 12, 14, 8, 35);
    await tester.pump(const Duration(minutes: 1));
    expect(tester.getTopLeft(line).dy, greaterThan(top));

    now = DateTime(2026, 12, 14, 20, 55);
    await tester.pump(const Duration(minutes: 1));
    expect(tester.getTopLeft(line).dy, closeTo(column.bottom - tester.getSize(line).height, 1));

    await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(line.hitTestable(), findsNothing);
    expect(todayColumn, findsNothing);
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
    // 地点拆分显示：楼名一行 + 房间号一行
    expect(find.text('文宗楼'), findsOneWidget);
    expect(find.text('1-106'), findsOneWidget);
    // 时间列显示默认作息的开始时刻
    expect(find.text('08:20'), findsOneWidget);
  });

  testWidgets('课名放不下才隐藏末尾括注，保留短课名的级别', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final start = mondayOfThisWeek().add(const Duration(hours: 8, minutes: 20));
    await pumpTimetable(tester, [
      for (var i = 0; i < 2; i++)
        course(
          id: i + 1,
          title: i == 0 ? '综合学术英语(新理工方向全英文教学实验班)' : '手球（三）',
          start: start.add(Duration(days: i)),
          end: start.add(Duration(days: i, minutes: 45)),
        ),
    ]);
    expect(find.text('综合学术英语'), findsOneWidget);
    expect(find.text('手球（三）'), findsOneWidget);
  });

  testWidgets('窄屏课程块完整显示楼名、教室号和可换行的地点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final monday = mondayOfThisWeek();
    final time = DateTime(monday.year, monday.month, monday.day, 8, 20);

    await pumpTimetable(tester, [
      course(
        title: 'Java 程序设计',
        start: time,
        end: time.add(const Duration(minutes: 95)),
        location: '文渊楼 C 座 129',
      ),
      course(
        id: 2,
        title: '手球（三）',
        start: time.add(const Duration(days: 1)),
        end: time.add(const Duration(days: 1, minutes: 95)),
        location: '长清湖校区手球场',
      ),
      course(
        id: 3,
        title: '毛概',
        start: time.add(const Duration(days: 2)),
        end: time.add(const Duration(days: 2, minutes: 45)),
        location: '文宗楼1-106',
      ),
    ]);

    // 窄屏长课名按可用高度换行，保留完整地点信息。
    final java = tester.widget<Text>(find.text('Java 程序设计'));
    final shortTitle = tester.widget<Text>(find.text('毛概'));
    expect(java.style?.fontSize, shortTitle.style?.fontSize);
    expect(java.maxLines, greaterThanOrEqualTo(4));
    expect(java.overflow, TextOverflow.ellipsis);
    for (final label in [
      '文渊楼',
      'C129',
      '长清湖校区手球场',
      '文宗楼',
      '1-106',
    ]) {
      final text = find.text(label);
      expect(text, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(text);
      final lastCharacter = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: label.length - 1, extentOffset: label.length),
      );
      expect(lastCharacter, isNotEmpty, reason: '应显示完整文字：$label');
    }
    final lastPeriodEnd = find.text('20:50');
    expect(lastPeriodEnd.hitTestable(), findsNothing);
    await tester.ensureVisible(lastPeriodEnd);
    await tester.pumpAndSettle();
    expect(lastPeriodEnd.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一门课同名同色，不同课不同名才可能异色', (tester) async {
    expect(
      courseBlockColor('操作系统★'),
      courseBlockColor('操作系统'),
      reason: '装饰符不影响配色',
    );
    // 自算哈希应跨调用稳定
    expect(courseBlockColor('高等数学'), courseBlockColor('高等数学'));
    // 首选色仍来自课程色板。
    expect(courseBlockPalette.contains(courseBlockColor('面向对象程序设计')), isTrue);
  });

  testWidgets('同日的首选色冲突时使用不同实色，同名课程保持一致', (tester) async {
    const firstTitle = '高等数学';
    final firstColor = courseBlockColor(firstTitle);
    final otherTitle = List.generate(200, (index) => '候选课程$index')
        .firstWhere((title) => courseBlockColor(title) == firstColor);
    final monday = mondayOfThisWeek();
    final start = DateTime(monday.year, monday.month, monday.day, 8, 20);
    final starts = [
      start,
      start.add(const Duration(minutes: 50)),
      start.add(const Duration(days: 1)),
    ];
    final titles = [firstTitle, otherTitle, '$firstTitle★'];
    final schedules = [
      for (var i = 0; i < starts.length; i++)
        course(
          id: i + 1,
          title: titles[i],
          start: starts[i],
          end: starts[i].add(const Duration(minutes: 45)),
        ),
    ];
    await pumpTimetable(tester, schedules);

    Container card(String title) => tester.widget<Container>(
          find.ancestor(
            of: find.text(title),
            matching: find.byWidgetPredicate(
              (widget) => widget is Container &&
                  widget.decoration is BoxDecoration &&
                  courseBlockPalette.contains(
                    (widget.decoration as BoxDecoration).color,
                  ),
            ),
          ),
        );
    final first = card(firstTitle);
    final other = card(otherTitle);
    final same = card('$firstTitle★');
    expect((first.decoration as BoxDecoration).color,
        isNot((other.decoration as BoxDecoration).color));
    expect((first.decoration as BoxDecoration).color,
        (same.decoration as BoxDecoration).color);
    expect(tester.getSize(find.byWidget(first)).height,
        WeekTimetableState.rowHeight);
    expect(
      tester.getTopLeft(find.byWidget(other)).dy -
          tester.getBottomLeft(find.byWidget(first)).dy,
      WeekTimetableState.rowGap,
      reason: '同日相邻节次的不同课程之间应有留白',
    );

    final colorOf = assignCourseColors(titles);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MonthGrid(
            month: monday,
            selectedDay: monday,
            schedulesByDay: {monday: schedules.take(2).toList()},
            courseColor: colorOf,
            onSelect: (_) {},
          ),
        ),
      ),
    );
    for (final block in [first, other]) {
      final fill = (block.decoration as BoxDecoration).color;
      expect(
        find.byWidgetPredicate((widget) {
          final decoration = widget is Container ? widget.decoration : null;
          return decoration is BoxDecoration &&
              decoration.shape == BoxShape.circle &&
              decoration.color == fill;
        }),
        findsOneWidget,
        reason: '日期下标须与课表卡片使用同一个实色',
      );
    }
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
    final periodMap = await LocalSettingsStore.resolvePeriodMap();
    var edited = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: WeekTimetable(
              termStart: null,
              periodMap: periodMap,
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
    final label = find.text('操作系统');
    final feedback = find.ancestor(of: label, matching: find.byType(AnimatedScale));
    final gesture = await tester.startGesture(tester.getCenter(label));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.widget<AnimatedScale>(feedback).scale, 0.98);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedScale>(feedback).scale, 1);
    expect(edited, 1);
  });
}
