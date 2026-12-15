import 'package:flutter/material.dart';

import '../models/course.dart';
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
import '../widgets/course_form_sheet.dart';
import '../widgets/schedule_form_sheet.dart';

/// 主页：月历 / 课表 / 提取 / 设置 四个页签，数据全部来自本地存储。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final LocalScheduleStore _store = LocalScheduleStore();
  final CourseStore _courseStore = CourseStore();
  final GlobalKey<TimetableScreenState> _timetableKey = GlobalKey<TimetableScreenState>();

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

  bool _notifyEnabled = true;
  int _defaultRemind = 15;

  static const List<String> _titles = ['我的日程', '课表', '提取日程', '设置'];

  /// 底部文字导航的页签名
  static const List<String> _navLabels = ['月历', '课表', '提取', '设置'];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  /// 月历显示的数据：真实日程 + 课程虚拟展开的上课实例（负 id，不参与多选）
  List<Schedule> get _displaySchedules {
    if (_courses.isEmpty || _termStart == null || _periodMap.isEmpty) {
      return _schedules;
    }
    return [..._schedules, ...expandCoursesForTerm(_courses, _termStart, _periodMap)];
  }

  /// 提醒排期数据：真实日程 + 未来一段时间内的课程实例
  List<Schedule> get _notificationSchedules {
    if (_courses.isEmpty) return _schedules;
    return [
      ..._schedules,
      ...expandCoursesForNotifications(_courses, _termStart, _periodMap),
    ];
  }

  /// 启动流程：迁移存量课程 → 读取本地数据与通知偏好
  Future<void> _bootstrap() async {
    await _courseStore.migrateFromSchedules(_store);
    final schedules = await _store.getAll();
    final courses = await _courseStore.getAll();
    final termStart = await LocalSettingsStore.loadTermStart();
    final periodEntries = await LocalSettingsStore.loadPeriodMap();
    final periodMap =
        await LocalSettingsStore.resolvePeriodMap(entries: periodEntries);
    final enabled = await SettingsService.loadNotifyEnabled();
    final remind = await SettingsService.loadDefaultRemind();
    if (!mounted) return;
    setState(() {
      _schedules = schedules.toList();
      _courses = courses.toList();
      _termStart = termStart;
      _periodEntries = periodEntries;
      _periodMap = periodMap;
      _notifyEnabled = enabled;
      _defaultRemind = remind;
      _loading = false;
    });
    if (_notifyEnabled) {
      await NotificationService.instance.syncAll(_notificationSchedules);
    }
  }

  /// 重新从本地库读取（新建/编辑/删除/导入后调用）
  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final schedules = await _store.getAll(forceReload: true);
      final courses = await _courseStore.getAll(forceReload: true);
      final termStart = await LocalSettingsStore.loadTermStart();
      final periodEntries = await LocalSettingsStore.loadPeriodMap();
      final periodMap =
          await LocalSettingsStore.resolvePeriodMap(entries: periodEntries);
      if (!mounted) return;
      setState(() {
        _schedules = schedules.toList();
        _courses = courses.toList();
        _termStart = termStart;
        _periodEntries = periodEntries;
        _periodMap = periodMap;
        _loading = false;
        // 数据变了（导入后被删过），把已经不存在 id 从选中集合里摘掉
        final validIds = schedules.map((item) => item.id).toSet();
        _selectedIds = _selectedIds.where(validIds.contains).toSet();
      });
      if (_notifyEnabled) {
        // 全量重排提醒：逻辑简单，且不会出现"改了时间但提醒没更新"的问题
        await NotificationService.instance.syncAll(_notificationSchedules);
      }
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _openForm({Schedule? schedule, DateTime? start, DateTime? end}) async {
    final saved = await ScheduleFormSheet.show(
      context,
      store: _store,
      schedule: schedule,
      defaultStart: start,
      defaultEnd: end,
      defaultRemindMinutes: _defaultRemind,
    );
    if (saved == true) {
      await _load();
      await _syncNotifications();
    }
  }

  /// 单条增删改之后重新排一次通知
  Future<void> _syncNotifications() async {
    if (!_notifyEnabled) return;
    await _store.getAll(forceReload: true);
    await NotificationService.instance.syncAll(_notificationSchedules);
  }

  /// 月历点击的条目：负 id 是课程虚拟实例 → 打开课程表单编辑整门课
  void _handleEdit(Schedule schedule) {
    if (schedule.id < 0) {
      _openCourseForm(courseId: -schedule.id);
      return;
    }
    _openForm(schedule: schedule);
  }

  /// 新建 / 编辑课程
  Future<void> _openCourseForm({int? courseId, int? prefillWeekday, int? prefillPeriod}) async {
    Course? existing;
    if (courseId != null) {
      for (final course in _courses) {
        if (course.id == courseId) {
          existing = course;
          break;
        }
      }
    }
    final periodMap = _periodMap.isNotEmpty
        ? _periodMap
        : await LocalSettingsStore.resolvePeriodMap();
    if (!mounted) return;
    final saved = await CourseFormSheet.show(
      context,
      store: _courseStore,
      periodMap: periodMap,
      course: existing,
      prefillWeekday: prefillWeekday,
      prefillPeriod: prefillPeriod,
      defaultRemindMinutes: _defaultRemind,
    );
    if (saved == true) {
      await _load();
      await _syncNotifications();
    }
  }

  Future<void> _exportIcs() async {
    try {
      final schedules = await _store.getAll();
      final bytes = buildCalendarBytes(schedules.toList());
      await ExportService.exportAndShare(bytes);
      if (!mounted) return;
      _snack('已导出 ${bytes.length ~/ 1024} KB 的 ICS 文件');
    } on FormatException catch (error) {
      if (!mounted) return;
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
      _schedules.isNotEmpty && _schedules.every((item) => _selectedIds.contains(item.id));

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
      _selectedIds = _allSelected ? <int>{} : _schedules.map((item) => item.id).toSet();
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
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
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
      await _syncNotifications();
      _snack('已删除 $deleted 条');
    } on FormatException catch (error) {
      if (!mounted) return;
      _snack(error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actionStyle = _index == 1
        ? IconButton.styleFrom(
            fixedSize: const Size(36, 40),
            padding: const EdgeInsets.all(6),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;
    final courseColor = assignCourseColors([
      for (final course in _courses) course.title,
      for (final schedule in _schedules) schedule.title,
    ]);
    return Scaffold(
      appBar: AppBar(
        // 压矮顶栏，突出月历/课表主体（WakeUp 几乎没有顶栏）
        toolbarHeight: 44,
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
            : (_index == 1 && _timetableWeekText.isNotEmpty)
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
                                  fontSize: 15.5,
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
                                  color: const Color(0xFFF0EDE7),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _isThisWeek ? '本周' : '回到本周',
                                  style: const TextStyle(
                                    fontSize: 9.5,
                                    height: 1.2,
                                    fontWeight: FontWeight.w500,
                                    color: Color(0xFF887F74),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          _timetableDateText,
                          style: const TextStyle(
                            fontSize: 9.5,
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
                // 月历、课表两个页签共用批量选择/刷新；课表页多选直接勾课程块
                if (_index == 0 || _index == 1)
                  IconButton(
                    style: actionStyle,
                    onPressed: _enterSelection,
                    icon: const Icon(Icons.checklist, size: 20),
                    tooltip: '批量选择',
                    visualDensity: VisualDensity.compact,
                  ),
                if (_index == 0 || _index == 1)
                  IconButton(
                    style: actionStyle,
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.refresh, size: 20),
                    tooltip: '刷新',
                    visualDensity: VisualDensity.compact,
                  ),
                if (_index == 1)
                  IconButton(
                    style: actionStyle,
                    onPressed: _loading
                        ? null
                        : () => _timetableKey.currentState?.openImportSheet(),
                    icon: const Icon(Icons.upload_file_outlined, size: 20),
                    tooltip: '导入课表',
                    visualDensity: VisualDensity.compact,
                  ),
                IconButton(
                  style: actionStyle,
                  onPressed: _exportIcs,
                  icon: const Icon(Icons.ios_share, size: 20),
                  tooltip: '导出 ICS',
                  visualDensity: VisualDensity.compact,
                ),
              ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          CalendarScreen(
            courseColor: courseColor,
            // 月历显示：真实日程 + 课程虚拟实例（负 id 点开走课程表单）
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
          TimetableScreen(
            courseColor: courseColor,
            key: _timetableKey,
            schedules: _schedules,
            courses: _courses,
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
          ExtractScreen(
            store: _store,
            onSaved: _load,
          ),
          SettingsScreen(
            scheduleCount: _schedules.length,
            termStart: _termStart,
            periodEntries: _periodEntries,
            onDataChanged: _load,
          ),
        ],
      ),
      // WakeUp 式底栏：只有文字没有图标；选中项用细下划线标记而非整项变蓝
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            color: AppTheme.background,
            border: const Border(top: BorderSide(color: Color(0xFFE8E4DE))),
          ),
          child: Row(
            children: [
              for (var i = 0; i < _navLabels.length; i++)
                Expanded(
                  child: InkWell(
                    onTap: () {
                      setState(() {
                        _index = i;
                        // 离开月历/课表时收起多选：这两个页签之外没有删除入口，
                        // 停留在选择模式却没有删除按钮会让人困惑
                        if (i > 1 && _selectionMode) {
                          _selectionMode = false;
                          _selectedIds = <int>{};
                        }
                      });
                    },
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _navLabels[i],
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                _index == i ? FontWeight.w600 : FontWeight.w400,
                            color: _index == i
                                ? const Color(0xFF1F2937)
                                : AppTheme.textMuted,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Container(
                          width: 13,
                          height: 3,
                          decoration: BoxDecoration(
                            color: _index == i
                                ? const Color(0xFF526778)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
