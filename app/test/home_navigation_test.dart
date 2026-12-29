import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schedule_extract_app/main.dart';
import 'package:schedule_extract_app/services/app_database.dart';
import 'package:schedule_extract_app/screens/timetable_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(AppDatabase.resetForTest);

  testWidgets('默认打开课表，只有课表页显示分享和导入', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const ScheduleExtractApp());
      await tester.pumpAndSettle();
      expect(find.byType(TimetableScreen), findsOneWidget);
      final share = find.byIcon(Icons.north_east_rounded);
      final upload = find.byIcon(Icons.arrow_downward_rounded);
      expect(tester.getSize(find.byType(NavigationBar)).height, 52);
      expect(tester.getSize(find.byType(AppBar)).height, 48);
      expect(share, findsOneWidget);
      expect(upload, findsOneWidget);
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('刷新'), findsOneWidget);
      await tester.tap(find.text('批量选择'));
      await tester.pumpAndSettle();
      expect(share, findsNothing);
      await tester.tap(find.byTooltip('退出多选'));
      await tester.pumpAndSettle();
      expect(share, findsOneWidget);
      for (final label in ['月历', '提取', '设置']) {
        await tester.tap(find.widgetWithText(NavigationDestination, label));
        await tester.pumpAndSettle();
        expect(share, findsNothing);
        expect(upload, findsNothing);
      }
      expect(find.textContaining('导出'), findsNothing);
      await tester.tap(find.text('节次时间'));
      await tester.pumpAndSettle();
      expect(find.text('添加节次'), findsOneWidget);
      await tester.tap(find.widgetWithText(NavigationDestination, '课表'));
      await tester.pumpAndSettle();
      expect(share, findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
