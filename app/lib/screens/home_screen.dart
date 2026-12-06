import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../services/api_client.dart';
import '../services/cache_service.dart';
import '../services/export_service.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import '../screens/calendar_screen.dart';
import '../screens/extract_screen.dart';
import '../screens/settings_screen.dart';
import '../widgets/schedule_form_sheet.dart';

/// 主页面：底部三个 Tab（日历 / 提取 / 设置），统一持有数据与刷新逻辑。
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.baseUrl,
    required this.onBaseUrlChanged,
    required this.onOwnerKeyChanged,
  });

  final ApiClient api;
  final String baseUrl;
  final ValueChanged<String> onBaseUrlChanged;

  /// 空间码变更回调（设置页改完同步到 ApiClient）
  final ValueChanged<String> onOwnerKeyChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;

  List<Schedule> _schedules = const [];
  bool _loading = true;
  bool _offline = false;
  String? _error;

  // 多选批量删除的状态放在这里：AppBar 的「已选 N 项 / 删除」和日历列表必须共用同一份，
  // 否则删除范围和界面上看到的勾选会不一致。
  bool _selectionMode = false;
  Set<int> _selectedIds = <int>{};

  ServerMeta? _meta;
  bool _notifyEnabled = true;
  int _defaultRemind = 15;

  static const List<String> _titles = ['我的日程', '提取日程', '设置'];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  /// 启动流程：先读缓存做首屏渲染，再拉服务端数据（失败则保留缓存并提示离线）
  Future<void> _bootstrap() async {
    final cached = await CacheService.load();
    final enabled = await SettingsService.loadNotifyEnabled();
    final remind = await SettingsService.loadDefaultRemind();
    if (mounted) {
      setState(() {
        _schedules = cached.isNotEmpty ? cached : _schedules;
        _notifyEnabled = enabled;
        _defaultRemind = remind;
        _loading = cached.isEmpty;
      });
    }
    await _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _offline = false;
    });

    try {
      final page = await widget.api.listSchedules(limit: 2000);
      final meta = await widget.api.meta();
      await CacheService.save(page.items);

      if (_notifyEnabled) {
        // 全量重排提醒：逻辑简单，且不会出现"改了时间但提醒没更新"的问题
        await NotificationService.instance.syncAll(page.items);
      }

      if (!mounted) return;
      setState(() {
        _schedules = page.items;
        _meta = meta;
        _loading = false;
        // 服务端数据变了（别处删过），把已经不存在 id 从选中集合里摘掉，
        // 避免"已选 3 项"里其实有 2 条早就没了
        final validIds = page.items.map((item) => item.id).toSet();
        _selectedIds = _selectedIds.where(validIds.contains).toSet();
      });
    } on ApiException catch (error) {
      final cached = await CacheService.load();
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _offline = _schedules.isNotEmpty || cached.isNotEmpty;
        if (cached.isNotEmpty) _schedules = cached;
        _loading = false;
      });
    }
  }

  Future<void> _openForm({Schedule? schedule, DateTime? start, DateTime? end}) async {
    final saved = await ScheduleFormSheet.show(
      context,
      api: widget.api,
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
    final page = await widget.api.listSchedules(limit: 2000);
    await NotificationService.instance.syncAll(page.items);
  }

  Future<void> _exportIcs() async {
    try {
      final bytes = await widget.api.exportIcs();
      await ExportService.exportAndShare(bytes);
      if (!mounted) return;
      _snack('已导出 ${bytes.length ~/ 1024} KB 的 ICS 文件');
    } on ApiException catch (error) {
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
      final deleted = await widget.api.bulkDelete(ids);
      if (!mounted) return;
      // 先退出选择模式再刷新：删除后列表会变短，停留在选择模式容易让人误以为没删掉
      setState(() {
        _selectionMode = false;
        _selectedIds = <int>{};
      });
      await _load();
      await _syncNotifications();
      // 以后端返回的条数为准：部分 id 可能已被其他端删掉，实际删除数会小于勾选数
      _snack('已删除 $deleted 条');
    } on ApiException catch (error) {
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
        title: Text(_selectionMode ? '已选 ${_selectedIds.length} 项' : _titles[_index]),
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
                if (_index == 0)
                  IconButton(
                    onPressed: _enterSelection,
                    icon: const Icon(Icons.checklist),
                    tooltip: '批量选择',
                  ),
                IconButton(
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh),
                  tooltip: '刷新',
                ),
                PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'export') _exportIcs();
                    if (value == 'settings') setState(() => _index = 2);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: 'export',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.ios_share, size: 18),
                        title: Text('导出 ICS'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'settings',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.settings_outlined, size: 18),
                        title: Text('设置'),
                      ),
                    ),
                  ],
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
            offline: _offline,
            onRefresh: _load,
            onEdit: (schedule) => _openForm(schedule: schedule),
            // 多选状态上提到这里，日历页只负责展示与转发点击
            selectionMode: _selectionMode,
            selectedIds: _selectedIds,
            onToggleSelect: _toggleSelect,
            onSelectAll: _toggleSelectAll,
            onClearSelection: () => setState(() => _selectedIds = <int>{}),
          ),
          ExtractScreen(
            api: widget.api,
            llmEnabled: _meta?.llmEnabled ?? false,
            onSaved: _load,
          ),
          SettingsScreen(
            api: widget.api,
            baseUrl: widget.baseUrl,
            onBaseUrlChanged: widget.onBaseUrlChanged,
            onOwnerKeyChanged: widget.onOwnerKeyChanged,
            scheduleCount: _schedules.length,
            llmEnabled: _meta?.llmEnabled ?? false,
            version: _meta?.version ?? '',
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
            // 离开日历时收起多选：AppBar 只在日历 Tab 提供删除入口，
            // 停留在选择模式却没有删除按钮会让人困惑
            if (value != 0 && _selectionMode) {
              _selectionMode = false;
              _selectedIds = <int>{};
            }
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.calendar_month_outlined),
            selectedIcon: Icon(Icons.calendar_month),
            label: '日历',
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