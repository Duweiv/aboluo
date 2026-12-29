import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:schedule_extract_app/main.dart';
import 'package:schedule_extract_app/services/course_store.dart';
import 'package:schedule_extract_app/services/app_database.dart';
import 'package:schedule_extract_app/services/local_settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 模拟文件选择和 PDF 字符坐标输出，后续走应用真实的解析、导入和刷新流程。
class _TestFilePicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    return FilePickerResult([
      PlatformFile(name: '课表.pdf', size: 1, bytes: Uint8List(1)),
    ]);
  }
}

class _TestPdfEngine extends Fake implements PdfrxEntryFunctions {
  @override
  Future<void> init() async {}

  @override
  Future<PdfDocument> openData(
    Uint8List data, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    String? sourceName,
    bool allowDataOwnershipTransfer = false,
    bool useProgressiveLoading = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) async =>
      _TestPdfDocument();
}

class _TestPdfDocument extends Fake implements PdfDocument {
  @override
  List<PdfPage> get pages => [_TestPdfPage()];

  @override
  Future<void> dispose() async {}
}

class _TestPdfPage extends Fake implements PdfPage {
  @override
  int get pageNumber => 1;

  @override
  Future<PdfPageRawText?> loadText() async {
    const lines = [
      ('星期一', 100.0, 700.0),
      ('星期二', 300.0, 700.0),
      ('高等数学', 100.0, 600.0),
      ('(3-4节)', 100.0, 580.0),
      ('2-3周/场地:教学楼A301/教师:张三/学分:4.0', 100.0, 560.0),
    ];
    final text = StringBuffer();
    final rects = <PdfRect>[];
    for (final (line, x, y) in lines) {
      text.writeln(line);
      for (var i = 0; i < line.length; i++) {
        rects.add(PdfRect(x + i * 6, y + 10, x + (i + 1) * 6, y));
      }
      rects.add(PdfRect.empty);
    }
    return PdfPageRawText(text.toString(), rects);
  }
}

Future<void> _openPreview(WidgetTester tester) async {
  await tester.pumpWidget(const ScheduleExtractApp());
  await tester.pumpAndSettle();
  for (final tooltip in ['导入课表', '分享日程（ICS）', '更多操作']) {
    final button = find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    );
    expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
    expect(button.hitTestable(), findsOneWidget);
  }
  await tester.tap(find.byTooltip('导入课表'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('点击选择课表 PDF'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('解析课表'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  const notifications =
      MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(AppDatabase.resetForTest);
  setUp(() {
    SharedPreferences.setMockInitialValues({'settings.notify_enabled': false});
    messenger.setMockMethodCallHandler(notifications, (_) async => true);
    FilePicker.platform = _TestFilePicker();
    Pdfrx.cacheDirectoryPath = '.';
    PdfrxEntryFunctions.instance = _TestPdfEngine();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(notifications, null);
  });

  testWidgets('首次导入使用默认作息，确认学期后立即显示有课的周', (tester) async {
    await _openPreview(tester);
    expect(find.textContaining('10:05-11:40'), findsOneWidget);
    final import = find.text('导入课程（1 门）');
    await tester.ensureVisible(import);
    await tester.tap(import);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final picker = find.byType(DatePickerDialog);
    final localizations = MaterialLocalizations.of(tester.element(picker));
    expect(
      tester
          .widget<DatePickerDialog>(picker)
          .selectableDayPredicate!(DateTime(2026, 12, 15)),
      isFalse,
    );
    await tester.tap(find.text(localizations.cancelButtonLabel));
    await tester.pumpAndSettle();
    expect(await CourseStore().getAll(), isEmpty);
    expect(await LocalSettingsStore.loadTermStart(), isNull);
    expect(await LocalSettingsStore.loadPeriodMap(), isEmpty);

    await tester.tap(import);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(localizations.okButtonLabel));
    await tester.pumpAndSettle();

    expect(find.text('高等数学'), findsOneWidget);
    expect(find.textContaining('第 2 周'), findsOneWidget);
    expect(find.text('回到本周'), findsOneWidget);
    expect(
        (await LocalSettingsStore.loadTermStart())?.weekday, DateTime.monday);
    expect(await LocalSettingsStore.loadPeriodMap(), hasLength(10));

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('高等数学'), findsOneWidget);
    await tester.tap(find.text('月历').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('课表').last);
    await tester.pumpAndSettle();
    expect(find.text('高等数学'), findsOneWidget);
    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);
    // 在打开连接的模拟时钟内关闭它，避免后续测试等待已结束的时钟。
    await AppDatabase.resetForTest();
  });

  testWidgets('已有学期和自定义节次时直接按原配置导入', (tester) async {
    final today = DateTime.now();
    final termStart =
        DateTime(today.year, today.month, today.day - today.weekday + 1);
    await LocalSettingsStore.saveTermStart(termStart);
    const customPeriod = PeriodMapEntry(key: '3', start: '10:10', end: '10:50');
    await LocalSettingsStore.savePeriodMap([customPeriod]);

    await _openPreview(tester);
    expect(find.textContaining('10:10-11:40'), findsOneWidget);
    final import = find.text('导入课程（1 门）');
    await tester.ensureVisible(import);
    await tester.tap(import);
    await tester.pumpAndSettle();

    expect(find.byType(DatePickerDialog), findsNothing);
    expect(find.text('高等数学'), findsOneWidget);
    final periods = await LocalSettingsStore.loadPeriodMap();
    expect(periods.single.start, customPeriod.start);
    expect(await LocalSettingsStore.loadTermStart(), termStart);
    await AppDatabase.resetForTest();
  });
}
