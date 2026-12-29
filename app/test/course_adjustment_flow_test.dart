import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/main.dart';
import 'package:schedule_extract_app/models/course.dart';
import 'package:schedule_extract_app/models/course_exception.dart';
import 'package:schedule_extract_app/services/app_database.dart';
import 'package:schedule_extract_app/services/course_store.dart';
import 'package:schedule_extract_app/services/weeks.dart';
import 'package:schedule_extract_app/screens/calendar_screen.dart';

void main() {
  testWidgets('旧版课程迁移后仅对本周停课，月历同步，调整记录可恢复', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await AppDatabase.resetForTest();
      final now = DateTime.now();
      final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
      final course = Course(
          id: 6,
          title: '操作系统',
          weekday: now.weekday,
          startPeriod: 1,
          endPeriod: 2,
          weeksSpec: parseWeeks('1-2周'),
          weeksText: '1-2周',
          location: 'A301');
      SharedPreferences.setMockInitialValues({
        'store.courses': jsonEncode([course.toJson()]),
        'settings.term_start_date': monday.toIso8601String(),
        'settings.notify_enabled': false,
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 760);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const ScheduleExtractApp());
      await tester.pumpAndSettle();

      Future<void> tap(String text) async {
        final finder = find.text(text).hitTestable();
        expect(finder, findsOneWidget);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      CalendarScreen calendar() => tester.widget<CalendarScreen>(
          find.byType(CalendarScreen, skipOffstage: false));
      expect(calendar().schedules, hasLength(2));
      await tap('操作系统');
      await tap('调整本次课程');
      await tap('停课');
      await tap('确认停课');
      expect(find.text('操作系统').hitTestable(), findsNothing);
      expect(calendar().schedules.single.courseSourceWeek, 2);
      expect((await CourseStore().getExceptions()).single.kind,
          CourseExceptionKind.cancel);
      expect((await CourseStore().getAll()).single.weeksSpec.weeks, [1, 2]);

      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tap('课程调整记录');
      await tap('操作系统 · 停课');
      await tap('撤销停课');
      await tap('撤销停课');
      expect(await CourseStore().getExceptions(), isEmpty);
      expect(calendar().schedules, hasLength(2));
      expect(find.text('操作系统').hitTestable(), findsOneWidget);
      await tester.tap(find.widgetWithText(NavigationDestination, '月历'));
      await tester.pumpAndSettle();
      final entry = find.text('操作系统');
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tap('操作系统');
      expect(find.text('编辑整门课'), findsOneWidget);
      await tap('调整本次课程');
      await tester.enterText(find.byType(TextFormField), '博学楼 302');
      await tester.pumpAndSettle();
      await tap('确认调课');
      expect(calendar().schedules.map((s) => s.location), ['博学楼 302', 'A301']);
      expect((await CourseStore().getAll()).single.location, 'A301');
    } finally {
      debugDefaultTargetPlatformOverride = null;
      await AppDatabase.resetForTest();
    }
  });
}
