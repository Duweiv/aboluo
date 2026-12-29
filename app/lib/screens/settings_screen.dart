import 'package:flutter/material.dart';

import '../services/local_schedule_store.dart';
import '../services/local_settings_store.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import '../theme/app_theme.dart';
import '../utils/constants.dart';
import '../utils/formatters.dart';
import '../widgets/term_start_picker.dart';

/// 设置页：学期设置（第 1 周周一、节次时间对照）、通知、本地数据。
///
/// 纯离线版：所有数据都在本机，不再有后端地址与空间码。
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.scheduleCount,
    required this.courseCount,
    required this.termStart,
    required this.periodEntries,
    this.onDataChanged,
  });

  final int scheduleCount;
  final int courseCount;
  final DateTime? termStart;
  final List<PeriodMapEntry> periodEntries;
  final Future<void> Function()? onDataChanged;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _notifyEnabled = true;
  int _defaultRemind = 15;

  /// 系统通知权限是否已授予（未授权时在开关旁提示）
  bool _permissionGranted = true;

  /// 第 1 周起始日期；null 表示未配置，此时周次一律显示【待确认】
  DateTime? get _termStart => widget.termStart;
  bool _savingTerm = false;

  /// 节次时间对照表（每行一条，如 `3-4 10:05-10:50`）
  List<PeriodMapEntry> get _periodMap => widget.periodEntries;
  bool _savingPeriod = false;

  /// 节次表的编辑模式：显示删除按钮与增改入口
  bool _editingPeriods = false;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final enabled = await SettingsService.loadNotifyEnabled();
    final remind = await SettingsService.loadDefaultRemind();
    final granted = await NotificationService.instance.hasPermission();
    if (!mounted) return;
    setState(() {
      _notifyEnabled = enabled;
      _defaultRemind = remind;
      _permissionGranted = granted;
    });
  }

  /// 第 1 周周一：底部弹层里提供「选择日期」与「清除」
  Future<void> _editTermStart() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading:
                  const Icon(Icons.event_outlined, color: AppTheme.primary),
              title: const Text('选择第 1 周的周一'),
              onTap: () => Navigator.pop(sheetContext, 'pick'),
            ),
            if (_termStart != null)
              ListTile(
                leading:
                    const Icon(Icons.delete_outline, color: Color(0xFFEF4444)),
                title: const Text('清除（周次将显示【待确认】）'),
                onTap: () => Navigator.pop(sheetContext, 'clear'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == 'pick') await _pickTermStart();
    if (action == 'clear') await _clearTermStart();
  }

  Future<void> _pickTermStart() async {
    final picked = await pickTermStart(context, current: _termStart);
    if (picked == null || !mounted) return;
    await _saveTermStart(picked, '已保存第 1 周起始日期');
  }

  Future<void> _clearTermStart() => _saveTermStart(null, '已清除，周次日期将显示为【待确认】');

  Future<void> _saveTermStart(DateTime? date, String message) async {
    setState(() => _savingTerm = true);
    try {
      await LocalSettingsStore.saveTermStart(date);
      if (!mounted) return;
      await widget.onDataChanged?.call();
      if (mounted) _snack(message);
    } finally {
      if (mounted) setState(() => _savingTerm = false);
    }
  }

  Future<void> _addPeriodEntry() async {
    final entry = await showDialog<PeriodMapEntry>(
      context: context,
      builder: (context) => const _PeriodEntryDialog(),
    );
    if (entry == null) return;

    final next = [..._periodMap, entry];
    final errors = LocalSettingsStore.validatePeriodEntries(next);
    if (errors.isNotEmpty) {
      _snack(errors.join('\n'));
      return;
    }
    setState(() => _savingPeriod = true);
    try {
      await LocalSettingsStore.savePeriodMap(next);
      if (!mounted) return;
      await widget.onDataChanged?.call();
      if (mounted) _snack('节次对照已保存');
    } on FormatException catch (error) {
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _savingPeriod = false);
    }
  }

  Future<void> _fillDefaultPeriods() async {
    setState(() => _savingPeriod = true);
    try {
      await LocalSettingsStore.savePeriodMap(defaultPeriodEntries);
      if (!mounted) return;
      await widget.onDataChanged?.call();
      if (mounted) _snack('已填入默认作息（长清校区），可逐条修改后自动保存');
    } on FormatException catch (error) {
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _savingPeriod = false);
    }
  }

  Future<void> _removePeriodEntry(int index) async {
    final next = [..._periodMap]..removeAt(index);
    setState(() => _savingPeriod = true);
    try {
      await LocalSettingsStore.savePeriodMap(next);
      if (!mounted) return;
      await widget.onDataChanged?.call();
    } on FormatException catch (error) {
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _savingPeriod = false);
    }
  }

  Future<void> _toggleNotify(bool value) async {
    if (value) {
      final granted = await NotificationService.instance.requestPermission();
      if (!mounted) return;
      setState(() => _permissionGranted = granted);
      if (!granted) {
        if (!mounted) return;
        setState(() => _notifyEnabled = false);
        _snack('系统未授予通知权限，请到系统设置中开启');
        await SettingsService.saveNotifyEnabled(false);
        return;
      }
    }
    setState(() => _notifyEnabled = value);
    await SettingsService.saveNotifyEnabled(value);
    if (!value) {
      await NotificationService.instance.cancelAll();
    } else {
      await widget.onDataChanged?.call();
    }
  }

  Future<void> _sendTestNotification() async {
    final granted = await NotificationService.instance.requestPermission();
    if (mounted) setState(() => _permissionGranted = granted);
    if (!granted) {
      _snack('系统未授予通知权限');
      return;
    }
    await NotificationService.instance.showTest();
    _snack('已发送测试通知，请查看通知栏');
  }

  /// 默认提前提醒：底部弹层单选
  Future<void> _pickDefaultRemind() async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('默认提前提醒',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
            for (final option in kRemindOptions)
              ListTile(
                title: Text(option.label),
                trailing: _defaultRemind == option.minutes
                    ? const Icon(Icons.check, color: AppTheme.primary)
                    : null,
                onTap: () => Navigator.pop(sheetContext, option.minutes),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || picked == _defaultRemind) return;
    setState(() => _defaultRemind = picked);
    await SettingsService.saveDefaultRemind(picked);
    await widget.onDataChanged?.call();
  }

  Future<void> _clearAllSchedules() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空个人日程'),
        content: Text('确定删除本机全部 ${widget.scheduleCount} 条个人日程？删除后无法恢复。'
            '课程和课程调整记录将保留。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final store = LocalScheduleStore();
    final all = await store.getAll();
    await store.bulkDelete(all.map((item) => item.id).toList());
    _snack('已清空个人日程');
    await widget.onDataChanged?.call();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final start = _termStart;
    final count = widget.scheduleCount;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            _group('学期与课表', const Color(0xFF4166B0), [
              ListTile(
                leading: const Icon(Icons.calendar_today_outlined),
                title: const Text('开学日期'),
                subtitle: Text(start == null
                    ? '选择第 1 周的周一'
                    : '${start.year} 年 ${start.month} 月 ${start.day} 日 · 第 1 周周一'),
                trailing: _arrow,
                onTap: _savingTerm ? null : _editTermStart,
              ),
              ListTile(
                leading: const Icon(Icons.schedule_outlined),
                title: const Text('节次时间'),
                subtitle: Text(_periodMap.isEmpty
                    ? '使用默认作息'
                    : '已设置 ${_periodMap.length} 个时段'),
                trailing: Icon(
                    _editingPeriods ? Icons.expand_less : Icons.expand_more),
                onTap: () => setState(() => _editingPeriods = !_editingPeriods),
              ),
              if (_editingPeriods) _periodEditor(),
            ]),
            _group('通知与提醒', const Color(0xFF23786F), [
              SwitchListTile(
                secondary: const Icon(Icons.notifications_none_rounded),
                title: const Text('日程提醒'),
                subtitle: _permissionGranted ? null : const Text('请在系统设置中允许通知'),
                value: _notifyEnabled,
                onChanged: _toggleNotify,
              ),
              ListTile(
                leading: const Icon(Icons.alarm_rounded),
                title: const Text('默认提醒时间'),
                subtitle: Text(Formatters.leadTime(_defaultRemind)),
                trailing: _arrow,
                onTap: _pickDefaultRemind,
              ),
              ListTile(
                leading: const Icon(Icons.send_outlined),
                title: const Text('发送测试通知'),
                trailing: _arrow,
                onTap: _sendTestNotification,
              ),
            ]),
            _group('本机数据', const Color(0xFF78654C), [
              ListTile(
                leading: const Icon(Icons.storage_rounded),
                title: Text('${widget.courseCount} 门课程 · $count 条个人日程'),
                subtitle: const Text('仅保存在本机，卸载前请先备份'),
              ),
              ListTile(
                enabled: count > 0,
                iconColor: Theme.of(context).colorScheme.error,
                textColor: Theme.of(context).colorScheme.error,
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('清空个人日程'),
                onTap: count == 0 ? null : _clearAllSchedules,
              ),
            ]),
            const SizedBox(height: 20),
            const Text('离线版  ·  2.2.0',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ],
        ),
      ),
    );
  }

  static const _arrow =
      Icon(Icons.chevron_right_rounded, color: AppTheme.textMuted);

  Widget _group(String title, Color accent, List<Widget> rows) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
          child: Text(title,
              style: TextStyle(
                  color: accent, fontWeight: FontWeight.w700, fontSize: 13)),
        ),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ListTileTheme(
            data: ListTileThemeData(
                iconColor: accent,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                horizontalTitleGap: 12,
                titleTextStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF202938)),
                subtitleTextStyle: const TextStyle(
                    fontSize: 12, height: 1.6, color: AppTheme.textMuted)),
            child: Column(
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0) const Divider(indent: 52, endIndent: 16),
                  row,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _periodEditor() {
    final entries = _periodMap.isEmpty ? defaultPeriodEntries : _periodMap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
      child: Column(
        children: [
          for (final (i, entry) in entries.indexed)
            Row(
              children: [
                Expanded(child: Text('第 ${entry.key} 节')),
                Text('${entry.start} – ${entry.end}',
                    style: const TextStyle(color: AppTheme.textMuted)),
                if (_periodMap.isNotEmpty)
                  IconButton(
                    tooltip: '删除第 ${entry.key} 节',
                    onPressed:
                        _savingPeriod ? null : () => _removePeriodEntry(i),
                    icon: const Icon(Icons.remove_circle_outline, size: 20),
                  )
                else
                  const SizedBox(height: 36, width: 12),
              ],
            ),
          if (_periodMap.isEmpty)
            const Text('添加节次可覆盖对应的默认时间。',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton(
                  onPressed: _savingPeriod ? null : _fillDefaultPeriods,
                  child: const Text('填入默认作息')),
              TextButton.icon(
                  onPressed: _savingPeriod ? null : _addPeriodEntry,
                  icon: const Icon(Icons.add),
                  label: const Text('添加节次')),
            ],
          ),
        ],
      ),
    );
  }
}

/// 新增节次对照的弹窗：节次键（3 或 3-4）+ 开始/结束时间。
class _PeriodEntryDialog extends StatefulWidget {
  const _PeriodEntryDialog();

  @override
  State<_PeriodEntryDialog> createState() => _PeriodEntryDialogState();
}

class _PeriodEntryDialogState extends State<_PeriodEntryDialog> {
  final TextEditingController _keyController = TextEditingController();
  TimeOfDay? _start;
  TimeOfDay? _end;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  String _fmt(TimeOfDay time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

  Future<void> _pick(bool isStart) async {
    final initial = isStart ? _start : _end;
    final picked = await showTimePicker(
      context: context,
      initialTime: initial ?? const TimeOfDay(hour: 8, minute: 0),
      helpText: isStart ? '选择开始时间' : '选择结束时间',
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _start = picked;
      } else {
        _end = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('添加节次对照'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _keyController,
            keyboardType: TextInputType.text,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '节次',
              hintText: '3 或 3-4',
              helperText: '单个节次或区段，与课表里的"第3-4节"对应',
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _pick(true),
                  child: Text(_start == null ? '开始时间' : _fmt(_start!)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _pick(false),
                  child: Text(_end == null ? '结束时间' : _fmt(_end!)),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: _start == null || _end == null
              ? null
              : () => Navigator.pop(
                    context,
                    PeriodMapEntry(
                      key: _keyController.text.trim(),
                      start: _fmt(_start!),
                      end: _fmt(_end!),
                    ),
                  ),
          child: const Text('添加'),
        ),
      ],
    );
  }
}
