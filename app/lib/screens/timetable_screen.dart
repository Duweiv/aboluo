import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/course_store.dart';
import '../services/local_schedule_store.dart';
import '../services/local_settings_store.dart';
import '../services/timetable_core.dart';
import '../services/timetable_parser.dart';
import '../services/weeks.dart';
import '../theme/app_theme.dart';
import '../widgets/course_form_sheet.dart';
import '../widgets/schedule_form_sheet.dart';
import '../widgets/term_start_picker.dart';
import '../widgets/week_timetable.dart';

/// 课表页：周课表为主体，导入课表入口在 AppBar 右上角图标，
/// 点击后以底部弹层完成 选 PDF → 解析核对 → 导入 的完整流程。
///
/// 点空白节次格子可新建课程或日程；课程实体点击后整门课编辑。
/// 多选状态由 HomeScreen 持有，与月历页共用同一套选中集合。
class TimetableScreen extends StatefulWidget {
  const TimetableScreen({
    super.key,
    required this.schedules,
    required this.courses,
    required this.termStart,
    required this.periodMap,
    required this.courseColor,
    required this.onEdit,
    required this.store,
    required this.courseStore,
    required this.onSaved,
    this.selectionMode = false,
    this.selectedIds = const <int>{},
    this.onToggleSelect,
    this.onHeaderChanged,
  });

  final List<Schedule> schedules;

  /// 课程实体（课表按周次筛选渲染，点课程块整门编辑）
  final List<Course> courses;
  final DateTime? termStart;
  final Map<int, (String, String)> periodMap;
  final Color Function(String) courseColor;
  final ValueChanged<Schedule> onEdit;

  final LocalScheduleStore store;
  final CourseStore courseStore;

  /// 入库成功后通知外层刷新课表
  final Future<void> Function() onSaved;

  /// 多选模式：点击课程块切换选中，而不是打开编辑
  final bool selectionMode;
  final Set<int> selectedIds;
  final ValueChanged<Schedule>? onToggleSelect;

  /// 课表左上角标题（周次 + 今天日期）变化时回调，透传给外层 AppBar
  final ValueChanged<WeekHeaderInfo>? onHeaderChanged;

  @override
  State<TimetableScreen> createState() => TimetableScreenState();
}

class TimetableScreenState extends State<TimetableScreen> {
  final GlobalKey<WeekTimetableState> _weekKey = GlobalKey<WeekTimetableState>();

  /// 打开「导入课表」底部弹层（AppBar 图标触发）
  void openImportSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => _ImportSheet(
        courseStore: widget.courseStore,
        onSaved: _onImported,
      ),
    );
  }

  Future<void> _onImported() async {
    if (!mounted) return;
    try {
      await widget.onSaved();
    } finally {
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _weekKey.currentState?.showWeekWithCourses();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }
  }

  /// 点击 AppBar 左上角标题时由外层调用：课表回到本周
  void goToThisWeek() => _weekKey.currentState?.goToThisWeek();

  /// 点击空白节次格子：弹窗选择新建课程或新建日程（预填日期与节次时间）
  Future<void> _onEmptyCellTap(DateTime day, int period) async {
    if (widget.selectionMode) return;
    final periodMap = widget.periodMap;
    final entry = periodMap[period];
    if (!mounted) return;
    if (entry == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('节次 $period 没有配置时间，请先到设置里补全')));
      return;
    }

    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            ListTile(
              leading: const Icon(Icons.class_outlined, color: AppTheme.primary),
              title: const Text('新建课程', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('按周次循环，出现在每周课表里',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              onTap: () => Navigator.pop(sheetContext, 'course'),
            ),
            ListTile(
              leading: const Icon(Icons.event_outlined, color: AppTheme.primary),
              title: const Text('新建日程', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('只安排这一天',
                  style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
              onTap: () => Navigator.pop(sheetContext, 'schedule'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;

    if (choice == 'course') {
      final saved = await CourseFormSheet.show(
        context,
        store: widget.courseStore,
        periodMap: periodMap,
        prefillWeekday: day.weekday,
        prefillPeriod: period,
      );
      if (saved == true) await widget.onSaved();
    } else if (choice == 'schedule') {
      final saved = await ScheduleFormSheet.show(
        context,
        store: widget.store,
        defaultStart: combineDateTime(day, entry.$1),
        defaultEnd: combineDateTime(day, entry.$2),
      );
      if (saved == true) await widget.onSaved();
    }
  }

  /// 点击课程块：整门课编辑
  Future<void> _onEditCourse(Course course) async {
    final periodMap = widget.periodMap;
    final saved = await CourseFormSheet.show(
      context,
      store: widget.courseStore,
      periodMap: periodMap,
      course: course,
    );
    if (saved == true) await widget.onSaved();
  }

  @override
  Widget build(BuildContext context) {
    final isEmpty = widget.schedules.isEmpty && widget.courses.isEmpty;
    return ListView(
      // 左侧 0：让课表时间列紧贴屏幕左边缘（WeekTimetable 内部自带右留白）
      padding: const EdgeInsets.fromLTRB(0, 6, 0, 24),
      children: [
        if (isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              children: [
                const Icon(Icons.grid_view_outlined, size: 42, color: Color(0xFFC3C9D6)),
                const SizedBox(height: 10),
                const Text(
                  '还没有课程',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  '点击右上角「导入课表」或直接点课表空白格子添加',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
        WeekTimetable(
          key: _weekKey,
          schedules: widget.schedules,
          courses: widget.courses,
          termStart: widget.termStart,
          periodMap: widget.periodMap,
          courseColor: widget.courseColor,
          onEdit: widget.onEdit,
          selectionMode: widget.selectionMode,
          selectedIds: widget.selectedIds,
          onToggleSelect: widget.onToggleSelect,
          onHeaderChanged: widget.onHeaderChanged,
          onEmptyCellTap: _onEmptyCellTap,
          onEditCourse: _onEditCourse,
        ),
        const SizedBox(height: 96),
      ],
    );
  }
}

/// 「导入课表」底部弹层：选择教务课表 PDF → 解析核对 → 导入为课程。
class _ImportSheet extends StatefulWidget {
  const _ImportSheet({
    required this.courseStore,
    required this.onSaved,
  });

  final CourseStore courseStore;

  /// 入库成功后通知外层刷新课表
  final Future<void> Function() onSaved;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  PlatformFile? _pickedFile;
  TimetableParse? _timetable;

  bool _busy = false;
  bool _importing = false;
  String? _error;

  bool get _canChangeFile => !_busy && !_importing;
  bool get _canParse => _pickedFile != null && _canChangeFile;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFC9D4EA),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                const Icon(Icons.upload_file_outlined,
                    size: 18, color: AppTheme.primary),
                const SizedBox(width: 8),
                const Text('导入课表',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                const Spacer(),
                _LocalBadge(),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              '选择教务系统导出的课表 PDF，解析核对后按课程导入',
              style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 12),
            _FilePickerBox(
              file: _pickedFile,
              onPick: _canChangeFile ? _pickFile : null,
              onClear: _canChangeFile
                  ? () => setState(() {
                      _pickedFile = null;
                      _timetable = null;
                      _error = null;
                    })
                  : null,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _canParse ? _parseTimetable : null,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.table_view, size: 18),
              label: Text(_timetable == null ? '解析课表' : '重新解析'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              _ErrorBox(message: _error!),
            ],
            if (_timetable != null) ...[
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: _TimetableCard(
                    parse: _timetable!,
                    importing: _importing,
                    onImport: _busy ? null : _importTimetable,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        withData: true,
      );
      if (!mounted || picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      if (file.size > 8 * 1024 * 1024) {
        setState(() => _error = '文件超过 8MB，请拆分后再处理');
        return;
      }
      setState(() {
        _pickedFile = file;
        _timetable = null;
        _error = null;
      });
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() => _error = '选择文件失败：$error');
    }
  }

  /// 读取选中文件的字节
  Future<Uint8List?> _fileBytes(PlatformFile file) async {
    if (file.bytes != null) return file.bytes;
    if (file.path == null) return null;
    return File(file.path!).readAsBytes();
  }

  /// 课表 PDF 解析：按坐标还原星期列，输出"待核对表格"
  Future<void> _parseTimetable() async {
    final file = _pickedFile;
    if (file == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final bytes = await _fileBytes(file);
      if (bytes == null) throw const FormatException('无法读取文件内容');
      final periodMap = await LocalSettingsStore.resolvePeriodMap();
      final parse = await parseTimetablePdf(bytes, periodMap);
      if (!mounted) return;
      setState(() {
        _timetable = parse;
        _busy = false;
        _error = parse.rows.isEmpty ? '没有解析出任何课程，请确认这是教务系统导出的课表 PDF' : null;
      });
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '课表解析失败：$error';
        _busy = false;
      });
    }
  }

  /// 把核对过的课表行导入为课程实体（一门课一份，不再按周展开成散日程）
  Future<void> _importTimetable() async {
    final parse = _timetable;
    if (_busy || _importing || parse == null || parse.rows.isEmpty) return;
    final sourceFilename = _pickedFile?.name;
    final onSaved = widget.onSaved;

    setState(() {
      _importing = true;
      _error = null;
    });

    String message;
    try {
      final savedTermStart = await LocalSettingsStore.loadTermStart();
      if (!mounted) return;
      final needsTermStart = savedTermStart?.weekday != DateTime.monday;
      final termStart = needsTermStart
          ? await pickTermStart(context)
          : savedTermStart;
      if (!mounted || termStart == null) return;

      final rows = parse.rows.map(_toRowInput).toList();
      final entries = await LocalSettingsStore.loadPeriodMap();
      final periodMap =
          await LocalSettingsStore.resolvePeriodMap(entries: entries);
      if (!mounted) return;
      final outcome = await widget.courseStore.importCourses(
        rows,
        periodMap: periodMap,
        sourceFilename: sourceFilename,
      );

      final skipReasons = outcome.skipped.map((e) => e.reason).toSet().join('、');
      if (outcome.created == 0 && outcome.duplicates == 0) {
        throw FormatException(
          skipReasons.isEmpty ? '没有可导入的课程' : '没有可导入的课程：$skipReasons',
        );
      }
      if (entries.isEmpty) {
        await LocalSettingsStore.savePeriodMap(defaultPeriodEntries);
      }
      if (needsTermStart) await LocalSettingsStore.saveTermStart(termStart);
      final skipSummary = outcome.skipped.isEmpty
          ? ''
          : '；跳过 ${outcome.skipped.length} 项（$skipReasons）';
      message =
          '导入完成：新增 ${outcome.created} 门课程，重复 ${outcome.duplicates} 门$skipSummary';
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException ? error.message : '导入失败：$error';
        });
      }
      return;
    } finally {
      if (mounted) setState(() => _importing = false);
    }

    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
      Navigator.of(context).pop();
    }
    await onSaved();
  }

  /// 把解析结果转成导入输入（周次优先用文本解析，缺文本时退回起止周 + 单双）
  TimetableRowInput _toRowInput(TimetableRow row) {
    WeekSpec? spec;
    if (row.weeksText.isNotEmpty) {
      spec = parseWeeks(row.weeksText);
      if (spec.isEmpty) spec = null;
    }
    if (spec == null && row.weekStart != null && row.weekEnd != null) {
      final paritySuffix = row.weekParity == 'odd'
          ? '(单)'
          : row.weekParity == 'even'
              ? '(双)'
              : '';
      spec = parseWeeks('${row.weekStart}-${row.weekEnd}周$paritySuffix');
      if (spec.isEmpty) spec = null;
    }
    return TimetableRowInput(
      title: row.title,
      weekday: row.weekday,
      weeksSpec: spec,
      weeksText: row.weeksText,
      startTime: row.startTime,
      endTime: row.endTime,
      location: row.location,
      teacher: row.teacher,
      teachingClass: row.teachingClass,
    );
  }
}

class _LocalBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.textMuted.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        '本地解析 · 离线',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
      ),
    );
  }
}

class _FilePickerBox extends StatelessWidget {
  const _FilePickerBox({
    required this.file,
    required this.onPick,
    required this.onClear,
  });

  final PlatformFile? file;
  final VoidCallback? onPick;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    if (file != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF5F7FD),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.description_outlined, size: 18, color: AppTheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    file!.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${(file!.size / 1024).toStringAsFixed(1)} KB',
                    style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                  ),
                ],
              ),
            ),
            TextButton(onPressed: onClear, child: const Text('移除')),
          ],
        ),
      );
    }

    return InkWell(
      onTap: onPick,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFAFBFF),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFC9D4EA), style: BorderStyle.solid),
        ),
        child: Column(
          children: [
            const Icon(Icons.cloud_upload_outlined, size: 28, color: AppTheme.primary),
            const SizedBox(height: 8),
            const Text(
              '点击选择课表 PDF',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 3),
            const Text(
              '支持 .pdf（≤ 8MB），全部本地处理',
              style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 15, color: Color(0xFF991B1B)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B), height: 1.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// 课表核对表格：确认后再展开导入。
class _TimetableCard extends StatelessWidget {
  const _TimetableCard({
    required this.parse,
    required this.importing,
    required this.onImport,
  });

  final TimetableParse parse;
  final bool importing;
  final VoidCallback? onImport;

  @override
  Widget build(BuildContext context) {
    final importable =
        parse.rows.where((row) => row.startTime != null && row.endTime != null).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              '解析出 ${parse.rows.length} 门课（${parse.pageCount} 页 / ${parse.fragmentCount} 个片段）',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
          ],
        ),
        if (parse.warnings.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 8, bottom: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFFDE68A)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: parse.warnings
                  .map((warning) => Text(
                        '· $warning',
                        style: const TextStyle(fontSize: 11, color: Color(0xFF92400E)),
                      ))
                  .toList(),
            ),
          ),
        for (final row in parse.rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: Text(
                    row.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${row.weekdayLabel} · ${row.periodLabel}',
                        style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (row.startTime != null && row.endTime != null)
                            '${row.startTime}-${row.endTime}'
                          else
                            '时间【待确认】',
                          row.weeksText.isEmpty ? '周次【待确认】' : row.weeksText,
                          if (row.location != null && row.location!.isNotEmpty) row.location!,
                          if (row.teacher != null && row.teacher!.isNotEmpty) row.teacher!,
                        ].join(' · '),
                        style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                      if (row.pending.isNotEmpty)
                        Text(
                          '待确认：${row.pending.join('、')}',
                          style: const TextStyle(fontSize: 10, color: Color(0xFF92400E)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: importing || importable == 0 ? null : onImport,
          icon: importing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.playlist_add, size: 18),
          label: Text(
            importable == 0
                ? '没有可直接导入的课程（时间待确认）'
                : '导入课程（$importable 门）',
          ),
        ),
      ],
    );
  }
}
