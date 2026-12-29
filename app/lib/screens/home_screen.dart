import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/course_exception.dart';
import '../models/schedule.dart';
import '../theme/app_theme.dart';
import '../theme/course_colors.dart';
import '../services/course_expansion.dart';
import '../services/course_store.dart';
import '../services/export_service.dart';
import '../services/ics_builder.dart';
import '../services/local_schedule_store.dart';
import '../services/local_settings_store.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import 'calendar_screen.dart';
import 'extract_screen.dart';
import 'settings_screen.dart';
import 'timetable_screen.dart';
import '../widgets/course_actions.dart';
import '../widgets/course_exception_sheet.dart';
import '../widgets/course_form_sheet.dart';
import '../widgets/schedule_form_sheet.dart';

/// 主页：课表 / 月历 / 提取 / 设置 四个页签，数据全部来自本地存储。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final LocalScheduleStore _store = LocalScheduleStore();
  final CourseStore _courseStore = CourseStore();
  final GlobalKey<TimetableScreenState> _timetableKey =
      GlobalKey<TimetableScreenState>();

  int _index = 0;
  List<Schedule> _schedules = const [];
  List<Course> _courses = const [];

  // 课程虚拟展开依赖的学期配置（随 _load 刷新）
  DateTime? _termStart;
  List<PeriodMapEntry> _periodEntries = const [];
  Map<int, (String, String)> _periodMap = const {};

  bool _loading = true;
  String? _error;

  // 课表页左上角标题（周次 + 今天日期），由 WeekTimetable 初始化/翻页时上报
  String _timetableWeekText = '';
  String _timetableDateText = '';
  bool _isThisWeek = true;

  // 多选批量删除的状态放在这里：AppBar 的「已选 N 项 / 删除」和日历列表必须共用同一份，
  // 否则删除范围和界面上看到的勾选会不一致。只作用于真实日程（正 id）。
  bool _selectionMode = false;
  Set<int> _selectedIds = <int>{};

  List<CourseException> _exceptions = const [];
  List<Schedule> _occurrences = const [];
  int _defaultRemind = 15;

  static const List<String> _titles = ['课表', '我的日程', '提取日程', '设置'];

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<Schedule> get _displaySchedules => [..._schedules, ..._occurrences];

  /// 首次打开数据库会自动迁移旧数据。若之前未配置学期，设置日期后再合并旧课次。
  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _courseStore.migrateFromSchedules(_store);
      final schedules = await _store.getAll();
      final courses = await _courseStore.getAll();
      final exceptions = await _courseStore.getExceptions();
      final termStart = await LocalSettingsStore.loadTermStart();
      final periodEntries = await LocalSettingsStore.loadPeriodMap();
      final periodMap =
          await LocalSettingsStore.resolvePeriodMap(entries: periodEntries);
      final enabled = await SettingsService.loadNotifyEnabled();
      final remind = await SettingsService.loadDefaultRemind();
      final occurrences = expandCoursesForTerm(courses, termStart, periodMap,
          exceptions: exceptions);
      if (!mounted) return;
      setState(() {
        _schedules = schedules;
        _courses = courses;
        _exceptions = exceptions;
        _occurrences = occurrences;
        _termStart = termStart;
        _periodEntries = periodEntries;
        _periodMap = periodMap;
        _defaultRemind = remind;
        _loading = false;
        final validIds = schedules.map((item) => item.id).toSet();
        _selectedIds = _selectedIds.where(validIds.contains).toSet();
      });
      if (enabled) {
        try {
          await NotificationService.instance.syncAll([
            ...schedules,
            ...courseNotifications(occurrences),
          ]);
        } on Exception {
          _snack('系统提醒未能更新，请检查通知权限后刷新');
        }
      }
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _error =
            error is FormatException ? error.message : '本机数据读取失败，请检查存储空间并重试';
        _loading = false;
      });
    }
  }

  Future<void> _openForm(
      {Schedule? schedule, DateTime? start, DateTime? end}) async {
    final saved = await ScheduleFormSheet.show(
      context,
      store: _store,
      schedule: schedule,
      defaultStart: start,
      defaultEnd: end,
      defaultRemindMinutes: _defaultRemind,
    );
    if (saved == true) await _load();
  }

  void _handleEdit(Schedule schedule) {
    final week = schedule.courseSourceWeek;
    if (week == null) {
      _openForm(schedule: schedule);
      return;
    }
    _courseActions(-schedule.id, week, schedule.courseException);
  }

  Future<void> _openHistory() async {
    final change = await showCourseHistory(
      context,
      courses: _courses,
      changes: _exceptions.reversed.toList(),
      termStart: _termStart,
    );
    if (change == null || !mounted) return;
    await _courseActions(change.courseId, change.sourceWeek, change);
  }

  Future<void> _courseActions(
      int courseId, int sourceWeek, CourseException? change) async {
    final course = _courses.where((item) => item.id == courseId).firstOrNull;
    if (course == null) return;
    final action = await showCourseActions(context,
        course: course,
        sourceWeek: sourceWeek,
        termStart: _termStart,
        change: change);
    if (action == null || !mounted) return;
    switch (action) {
      case CourseAction.editSeries:
        final saved = await CourseFormSheet.show(
          context,
          store: _courseStore,
          periodMap: _periodMap,
          course: course,
          defaultRemindMinutes: _defaultRemind,
        );
        if (saved == true) await _load();
      case CourseAction.undo:
        if (change != null) await _undoChange(course, change);
      case CourseAction.adjust:
      case CourseAction.addMakeup:
        final termStart = _termStart;
        if (termStart == null) return;
        final addMakeup = action == CourseAction.addMakeup;
        final schedules = _displaySchedules;
        final draft = await CourseExceptionSheet.show(
          context,
          course: course,
          sourceWeek: sourceWeek,
          termStart: termStart,
          periodMap: _periodMap,
          existing: addMakeup ? null : change,
          makeupOnly: addMakeup,
          findConflicts: (draft) => courseConflicts(
            course: course,
            draft: draft,
            termStart: termStart,
            periodMap: _periodMap,
            schedules: schedules,
          ),
        );
        if (draft == null || !mounted) return;
        await _writeChange(() => _courseStore.saveException(draft),
            '${course.title}已${draft.kind.label}，可在「课程调整记录」中撤销');
    }
  }

  Future<void> _undoChange(Course course, CourseException change) async {
    final undo = '撤销${change.kind.label}';
    final result = change.kind == CourseExceptionKind.makeup
        ? '移除本次补课，其他安排不变。'
        : '恢复第${change.sourceWeek}周的原始上课安排，其他安排不变。';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('确定$undo？'),
        content: Text('「${course.title}」将$result'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true), child: Text(undo)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _writeChange(() => _courseStore.deleteException(change.id), '已$undo');
  }

  Future<void> _writeChange(
      Future<void> Function() write, String message) async {
    try {
      await write();
      await _load();
      if (_error == null) _snack(message);
    } on FormatException catch (error) {
      _snack(error.message);
    } on Exception {
      _snack('无法保存调整，请刷新后重试');
    }
  }

  Future<void> _exportIcs() async {
    if (_courses.isNotEmpty && _termStart == null) {
      _snack('请先在设置中选择开学日期，再分享课表');
      return;
    }
    List<Schedule> items = _displaySchedules;
    if (_occurrences.isNotEmpty && _schedules.isNotEmpty) {
      final all = await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.calendar_view_week_rounded),
              title: const Text('仅分享课表'),
              subtitle: const Text('包含调课和补课，跳过已停的课'),
              onTap: () => Navigator.pop(context, false),
            ),
            ListTile(
              leading: const Icon(Icons.calendar_month_rounded),
              title: const Text('分享课表和个人日程'),
              onTap: () => Navigator.pop(context, true),
            ),
          ]),
        ),
      );
      if (all == null || !mounted) return;
      if (!all) items = _occurrences;
    }
    if (items.isEmpty) {
      _snack('暂无可分享的日程');
      return;
    }
    try {
      final bytes = buildCalendarBytes(items);
      await ExportService.exportAndShare(bytes);
      _snack('已导出 ${items.length} 条日程');
    } on FormatException catch (error) {
      _snack(error.message);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ------------------------------------------------------------------ //
  // 多选批量删除
  // ------------------------------------------------------------------ //

  /// 当前是否"全部日程都已选中"，决定按钮显示「全选」还是「取消全选」
  bool get _allSelected =>
      _schedules.isNotEmpty &&
      _schedules.every((item) => _selectedIds.contains(item.id));

  void _enterSelection() => setState(() {
        _selectionMode = true;
        _selectedIds = <int>{};
      });

  void _exitSelection() {
    if (!_selectionMode && _selectedIds.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedIds = <int>{};
    });
  }

  void _toggleSelect(Schedule schedule) {
    setState(() {
      // 新建集合而不是原地改，日历页靠 setState 重建才能正确判断选中态
      final next = {..._selectedIds};
      if (!next.remove(schedule.id)) next.add(schedule.id);
      _selectedIds = next;
    });
  }

  void _toggleSelectAll() {
    setState(() {
      _selectedIds =
          _allSelected ? <int>{} : _schedules.map((item) => item.id).toSet();
    });
  }

  Future<void> _deleteSelected() async {
    final ids = _selectedIds.toList();
    if (ids.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('批量删除'),
        content: Text('确定删除选中的 ${ids.length} 条日程？不可恢复'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final deleted = await _store.bulkDelete(ids);
      // 先退出选择模式再刷新：删除后列表会变短，停留在选择模式容易让人误以为没删掉
      setState(() {
        _selectionMode = false;
        _selectedIds = <int>{};
      });
      await _load();
      _snack('已删除 $deleted 条');
    } on FormatException catch (error) {
      if (!mounted) return;
      _snack(error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('重新读取')),
            ]),
          ),
        ),
      );
    }
    final actionStyle =
        IconButton.styleFrom(minimumSize: const Size.square(48));
    final courseColor = assignCourseColors([
      for (final course in _courses) course.title,
      for (final schedule in _schedules) schedule.title,
    ]);
    return Scaffold(
      backgroundColor: _index == 0 ? Colors.white : null,
      appBar: AppBar(
        backgroundColor: _index == 0 ? Colors.white : null,
        scrolledUnderElevation: 0,
        // 压矮顶栏，突出月历/课表主体（WakeUp 几乎没有顶栏）
        toolbarHeight: _index == 0 ? 48 : 52,
        // 选择模式下用关闭按钮收起，避免误以为返回键会只是退出多选
        leading: _selectionMode
            ? IconButton(
                onPressed: _exitSelection,
                icon: const Icon(Icons.close, size: 20),
                tooltip: '退出多选',
                visualDensity: VisualDensity.compact,
              )
            : null,
        title: _selectionMode
            // 选择模式下显示「已选 N 项」，两页签共用
            ? Text('已选 ${_selectedIds.length} 项')
            : (_index == 0 && _timetableWeekText.isNotEmpty)
                // 课表页：WakeUp 式左上角「周次 + 今天日期」，点击回到本周
                ? GestureDetector(
                    onTap: () => _timetableKey.currentState?.goToThisWeek(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _timetableWeekText,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF111827),
                                  height: 1.15,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFEDF4FF),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _isThisWeek ? '本周' : '回到本周',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    height: 1.2,
                                    fontWeight: FontWeight.w500,
                                    color: AppTheme.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          _timetableDateText,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF90949B),
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  )
                : Text(_titles[_index]),
        actions: _selectionMode
            ? [
                TextButton(
                  onPressed: _toggleSelectAll,
                  child: Text(_allSelected ? '取消全选' : '全选'),
                ),
                IconButton(
                  // 没有勾选任何项时删除按钮不可用，避免弹出"删除 0 条"的确认框
                  onPressed: _selectedIds.isEmpty ? null : _deleteSelected,
                  icon: const Icon(Icons.delete_outline, size: 20),
                  tooltip: '删除所选',
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 4),
              ]
            : [
                if (_index == 0) ...[
                  IconButton(
                    style: actionStyle,
                    onPressed: _loading
                        ? null
                        : () => _timetableKey.currentState?.openImportSheet(),
                    icon: const Icon(Icons.arrow_downward_rounded, size: 22),
                    tooltip: '导入课表',
                  ),
                  IconButton(
                    style: actionStyle,
                    onPressed: _loading ? null : _exportIcs,
                    icon: const Icon(Icons.north_east_rounded, size: 21),
                    tooltip: '分享日程（ICS）',
                  ),
                ],
                if (_index <= 1)
                  PopupMenuButton<VoidCallback>(
                    style: actionStyle,
                    tooltip: '更多操作',
                    icon: const Icon(Icons.more_horiz_rounded),
                    onSelected: (action) => action(),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        enabled: !_loading,
                        value: _openHistory,
                        child: const ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.history_rounded),
                          title: Text('课程调整记录'),
                        ),
                      ),
                      PopupMenuItem(
                        value: _enterSelection,
                        child: const ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.checklist_rounded),
                          title: Text('批量选择'),
                        ),
                      ),
                      PopupMenuItem(
                        enabled: !_loading,
                        value: _load,
                        child: const ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.refresh_rounded),
                          title: Text('刷新'),
                        ),
                      ),
                    ],
                  ),
              ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          TimetableScreen(
            courseColor: courseColor,
            key: _timetableKey,
            schedules: _schedules,
            courseOccurrences: _occurrences,
            termStart: _termStart,
            periodMap: _periodMap,
            onEdit: _handleEdit,
            store: _store,
            courseStore: _courseStore,
            onSaved: _load,
            // 多选状态与月历页共用同一份，AppBar 的全选/删除对两个页签生效
            selectionMode: _selectionMode,
            selectedIds: _selectedIds,
            onToggleSelect: _toggleSelect,
            // 课表翻页时更新 AppBar 左上角的周次标题
            onHeaderChanged: (info) {
              if (!mounted) return;
              setState(() {
                _timetableWeekText = info.weekText;
                _timetableDateText = info.dateText;
                _isThisWeek = info.isThisWeek;
              });
            },
          ),
          CalendarScreen(
            courseColor: courseColor,
            // 月历显示：真实日程 + 课程虚拟实例（点开可选择本次或整门课）
            schedules: _displaySchedules,
            loading: _loading,
            error: _error,
            onRefresh: _load,
            onEdit: _handleEdit,
            // 「＋ 新建」入口：预填所选日期
            onAddSchedule: (day) => _openForm(
              start: DateTime(day.year, day.month, day.day, 9),
              end: DateTime(day.year, day.month, day.day, 10),
            ),
            // 多选状态上提到这里，日历页只负责展示与转发点击
            selectionMode: _selectionMode,
            selectedIds: _selectedIds,
            onToggleSelect: _toggleSelect,
            onSelectAll: _toggleSelectAll,
            onClearSelection: () => setState(() => _selectedIds = <int>{}),
          ),
          ExtractScreen(
            store: _store,
            onSaved: _load,
          ),
          SettingsScreen(
            scheduleCount: _schedules.length,
            courseCount: _courses.length,
            termStart: _termStart,
            periodEntries: _periodEntries,
            onDataChanged: _load,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        height: 52,
        labelPadding: EdgeInsets.zero,
        selectedIndex: _index,
        onDestinationSelected: (index) {
          setState(() {
            _index = index;
            if (index > 1 && _selectionMode) {
              _selectionMode = false;
              _selectedIds = <int>{};
            }
          });
        },
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.view_week_outlined),
              selectedIcon: Icon(Icons.view_week, color: AppTheme.primary),
              label: '课表'),
          NavigationDestination(
              icon: Icon(Icons.calendar_month_outlined),
              selectedIcon: Icon(Icons.calendar_month, color: AppTheme.primary),
              label: '月历'),
          NavigationDestination(
              icon: Icon(Icons.document_scanner_outlined),
              selectedIcon:
                  Icon(Icons.document_scanner, color: AppTheme.primary),
              label: '提取'),
          NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings, color: AppTheme.primary),
              label: '设置'),
        ],
      ),
    );
  }
}
