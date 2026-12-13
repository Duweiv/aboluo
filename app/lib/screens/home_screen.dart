import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../theme/app_theme.dart';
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
import '../widgets/schedule_form_sheet.dart';

/// 主页：月历 / 课表 / 提取 / 设置 四个页签，数据全部来自本地存储。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final LocalScheduleStore _store = LocalScheduleStore();
  final GlobalKey<TimetableScreenState> _timetableKey = GlobalKey<TimetableScreenState>();

  int _index = 0;
  List<Schedule> _schedules = const [];
  bool _loading = true;
  String? _error;

  // 课表页左上角标题（周次 + 今天日期），由 WeekTimetable 初始化/翻页时上报
  String _timetableWeekText = '';
  String _timetableDateText = '';

  // 多选批量删除的状态放在这里：AppBar 的「已选 N 项 / 删除」和日历列表必须共用同一份，
  // 否则删除范围和界面上看到的勾选会不一致。
  bool _selectionMode = false;
  Set<int> _selectedIds = <int>{};

  bool _notifyEnabled = true;
  int _defaultRemind = 15;

  static const List<String> _titles = ['我的日程', '课表', '提取日程', '设置'];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  /// 启动流程：读取本地日程与通知偏好
  Future<void> _bootstrap() async {
    final schedules = await _store.getAll();
    final enabled = await SettingsService.loadNotifyEnabled();
    final remind = await SettingsService.loadDefaultRemind();
    if (!mounted) return;
    setState(() {
      _schedules = schedules.toList();
      _notifyEnabled = enabled;
      _defaultRemind = remind;
      _loading = false;
    });
    if (_notifyEnabled) {
      await NotificationService.instance.syncAll(_schedules);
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
      if (_notifyEnabled) {
        // 全量重排提醒：逻辑简单，且不会出现"改了时间但提醒没更新"的问题
        await NotificationService.instance.syncAll(schedules);
      }
      if (!mounted) return;
      setState(() {
        _schedules = schedules.toList();
        _loading = false;
        // 数据变了（导入后被删过），把已经不存在 id 从选中集合里摘掉
        final validIds = schedules.map((item) => item.id).toSet();
        _selectedIds = _selectedIds.where(validIds.contains).toSet();
      });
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
    final schedules = await _store.getAll(forceReload: true);
    await NotificationService.instance.syncAll(schedules.toList());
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
    return Scaffold(
      appBar: AppBar(
        // 选择模式下用关闭按钮收起，避免误以为返回键会只是退出多选
        leading: _selectionMode
            ? IconButton(
                onPressed: _exitSelection,
                icon: const Icon(Icons.close),
                tooltip: '退出多选',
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
                        Text(
                          _timetableWeekText,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1F2937),
                            height: 1.15,
                          ),
                        ),
                        Text(
                          _timetableDateText,
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppTheme.textMuted,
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
                  icon: const Icon(Icons.delete_outline),
                  tooltip: '删除所选',
                ),
                const SizedBox(width: 4),
              ]
            : [
                // 月历、课表两个页签共用批量选择/刷新；课表页多选直接勾课程块
                if (_index == 0 || _index == 1)
                  IconButton(
                    onPressed: _enterSelection,
                    icon: const Icon(Icons.checklist),
                    tooltip: '批量选择',
                  ),
                if (_index == 0 || _index == 1)
                  IconButton(
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.refresh),
                    tooltip: '刷新',
                  ),
                if (_index == 1)
                  IconButton(
                    onPressed: () => _timetableKey.currentState?.openImportSheet(),
                    icon: const Icon(Icons.upload_file_outlined),
                    tooltip: '导入课表',
                  ),
                IconButton(
                  onPressed: _exportIcs,
                  icon: const Icon(Icons.ios_share),
                  tooltip: '导出 ICS',
                ),
              ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          CalendarScreen(
            schedules: _schedules,
            loading: _loading,
            error: _error,
            onRefresh: _load,
            onEdit: (schedule) => _openForm(schedule: schedule),
            // 多选状态上提到这里，日历页只负责展示与转发点击
            selectionMode: _selectionMode,
            selectedIds: _selectedIds,
            onToggleSelect: _toggleSelect,
            onSelectAll: _toggleSelectAll,
            onClearSelection: () => setState(() => _selectedIds = <int>{}),
          ),
          TimetableScreen(
            key: _timetableKey,
            schedules: _schedules,
            onEdit: (schedule) => _openForm(schedule: schedule),
            store: _store,
            termStartLoader: LocalSettingsStore.loadTermStart,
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
              });
            },
          ),
          ExtractScreen(
            store: _store,
            onSaved: _load,
          ),
          SettingsScreen(
            scheduleCount: _schedules.length,
            onDataChanged: _load,
          ),
        ],
      ),
      floatingActionButton: _index == 0 && !_selectionMode
          ? FloatingActionButton.extended(
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add),
              label: const Text('新建日程'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (value) {
          setState(() {
            _index = value;
            // 离开月历/课表时收起多选：这两个页签之外没有删除入口，
            // 停留在选择模式却没有删除按钮会让人困惑
            if (value > 1 && _selectionMode) {
              _selectionMode = false;
              _selectedIds = <int>{};
            }
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.calendar_month_outlined),
            selectedIcon: Icon(Icons.calendar_month),
            label: '月历',
          ),
          NavigationDestination(
            icon: Icon(Icons.grid_view_outlined),
            selectedIcon: Icon(Icons.grid_view),
            label: '课表',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome),
            label: '提取',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: '设置',
          ),
        ],
      ),
    );
  }
}
