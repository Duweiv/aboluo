import 'package:flutter/material.dart';

import '../services/ics_builder.dart';
import '../services/export_service.dart';
import '../services/local_schedule_store.dart';
import '../services/local_settings_store.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import '../theme/app_theme.dart';
import '../utils/constants.dart';
import '../utils/formatters.dart';

/// 设置页：学期设置（第 1 周周一、节次时间对照）、通知、ICS 导出、本地数据。
///
/// 纯离线版：所有数据都在本机，不再有后端地址与空间码。
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.scheduleCount,
    this.onDataChanged,
  });

  final int scheduleCount;
  final Future<void> Function()? onDataChanged;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _notifyEnabled = true;
  int _defaultRemind = 15;

  /// 第 1 周起始日期；null 表示未配置，此时周次一律显示【待确认】
  DateTime? _termStart;
  bool _savingTerm = false;

  /// 节次时间对照表（每行一条，如 `3-4 10:00-11:40`）
  List<PeriodMapEntry> _periodMap = const [];
  bool _savingPeriod = false;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
    _loadTermStart();
    _loadPeriodMap();
  }

  Future<void> _loadPreferences() async {
    final enabled = await SettingsService.loadNotifyEnabled();
    final remind = await SettingsService.loadDefaultRemind();
    if (!mounted) return;
    setState(() {
      _notifyEnabled = enabled;
      _defaultRemind = remind;
    });
  }

  Future<void> _loadTermStart() async {
    final termStart = await LocalSettingsStore.loadTermStart();
    if (!mounted) return;
    setState(() => _termStart = termStart);
  }

  Future<void> _loadPeriodMap() async {
    final entries = await LocalSettingsStore.loadPeriodMap();
    if (!mounted) return;
    setState(() => _periodMap = entries);
  }

  Future<void> _pickTermStart() async {
    final now = DateTime.now();
    final initial = _termStart ?? DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
      helpText: '选择第 1 周的周一',
    );
    if (picked == null) return;
    if (picked.weekday != DateTime.monday) {
      // 周次换算以周一为锚点，选错日期会整体错一周，这里直接提示而不是自动修正
      _snack('请选择周一：第 1 周必须以周一为起点');
      return;
    }
    setState(() => _savingTerm = true);
    await LocalSettingsStore.saveTermStart(picked);
    if (!mounted) return;
    setState(() {
      _termStart = picked;
      _savingTerm = false;
    });
    _snack('已保存第 1 周起始日期');
    await widget.onDataChanged?.call();
  }

  Future<void> _clearTermStart() async {
    setState(() => _savingTerm = true);
    await LocalSettingsStore.saveTermStart(null);
    if (!mounted) return;
    setState(() {
      _termStart = null;
      _savingTerm = false;
    });
    _snack('已清除，周次日期将显示为【待确认】');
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
      setState(() => _periodMap = next);
      _snack('节次对照已保存');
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
      setState(() => _periodMap = defaultPeriodEntries);
      _snack('已填入默认作息（长清校区），可逐条修改后自动保存');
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
      setState(() => _periodMap = next);
    } on FormatException catch (error) {
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _savingPeriod = false);
    }
  }

  Future<void> _toggleNotify(bool value) async {
    if (value) {
      final granted = await NotificationService.instance.requestPermission();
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
    if (!granted) {
      _snack('系统未授予通知权限');
      return;
    }
    await NotificationService.instance.showTest();
    _snack('已发送测试通知，请查看通知栏');
  }

  bool _exporting = false;

  Future<void> _exportIcs() async {
    setState(() => _exporting = true);
    try {
      final store = LocalScheduleStore();
      final schedules = await store.getAll();
      final bytes = buildCalendarBytes(schedules.toList());
      final file = await ExportService.exportAndShare(bytes);
      if (!mounted) return;
      _snack('已导出 ${bytes.length ~/ 1024} KB：${file.path.split('/').last}');
    } on FormatException catch (error) {
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _clearAllSchedules() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空全部日程'),
        content: Text('确定删除本机全部 ${widget.scheduleCount} 条日程？不可恢复。'
            '建议先「导出 ICS」备份。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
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
    _snack('已清空全部日程');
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
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _section(
          title: '学期设置',
          subtitle: '周次换算成公历日期必须有锚点；未设置时一律显示【待确认】',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.event_note_outlined, size: 20),
                title: const Text('第 1 周的周一'),
                subtitle: Text(
                  _termStart == null
                      ? '【待确认】未设置'
                      : '${Formatters.fullDate(_termStart!)}（周一）',
                  style: TextStyle(
                    color: _termStart == null ? AppTheme.textMuted : null,
                    fontWeight: _termStart == null ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_termStart != null)
                      IconButton(
                        onPressed: _savingTerm ? null : _clearTermStart,
                        icon: const Icon(Icons.close, size: 18),
                        tooltip: '清除',
                      ),
                    IconButton(
                      onPressed: _savingTerm ? null : _pickTermStart,
                      icon: _savingTerm
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.edit_calendar_outlined, size: 18),
                      tooltip: '设置',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '节次时间对照',
          subtitle: '课表 PDF 只标节次不标钟点，需要你学校提供对照（如 3-4 → 10:00-11:40）',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_periodMap.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '未自定义：解析课表时自动套用默认作息（长清校区，见下方按钮），'
                    '填入后可逐条修改',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                ),
              for (var index = 0; index < _periodMap.length; index++)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: const Icon(Icons.schedule_outlined, size: 18),
                  title: Text(
                    '第 ${_periodMap[index].key} 节',
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    '${_periodMap[index].start} - ${_periodMap[index].end}',
                    style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  trailing: IconButton(
                    onPressed: _savingPeriod ? null : () => _removePeriodEntry(index),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    tooltip: '删除',
                  ),
                ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _savingPeriod ? null : _fillDefaultPeriods,
                      icon: const Icon(Icons.restore_outlined, size: 18),
                      label: const Text('填入默认作息'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _savingPeriod ? null : _addPeriodEntry,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('添加节次对照'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '提醒通知',
          subtitle: '依赖系统本地通知，无需后台常驻、无需联网',
          child: Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _notifyEnabled,
                onChanged: _toggleNotify,
                title: const Text('开启日程提醒', style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  '新建/修改日程后会自动重排提醒',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('默认提前提醒', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                  Formatters.leadTime(_defaultRemind),
                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
                trailing: DropdownButton<int>(
                  value: _defaultRemind,
                  underline: const SizedBox.shrink(),
                  items: kRemindOptions
                      .map(
                        (option) => DropdownMenuItem(
                          value: option.minutes,
                          child: Text(option.label, style: const TextStyle(fontSize: 13)),
                        ),
                      )
                      .toList(),
                  onChanged: (value) async {
                    if (value == null) return;
                    setState(() => _defaultRemind = value);
                    await SettingsService.saveDefaultRemind(value);
                  },
                ),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: _sendTestNotification,
                icon: const Icon(Icons.notifications_active_outlined, size: 18),
                label: const Text('发送一条测试通知'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '导出到系统日历',
          subtitle: '本地生成标准 ICS 文件，可导入 iOS/安卓/Google 日历',
          child: FilledButton.icon(
            onPressed: _exporting ? null : _exportIcs,
            icon: _exporting
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.ios_share, size: 18),
            label: const Text('导出 ICS 并分享'),
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '本地数据',
          subtitle: '日程全部保存在本机，卸载应用前请先导出备份',
          child: Column(
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('日程总数', style: TextStyle(fontSize: 13)),
                trailing: Text(
                  '${widget.scheduleCount} 条',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: widget.scheduleCount == 0 ? null : _clearAllSchedules,
                icon: const Icon(Icons.delete_forever_outlined, size: 18),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFEF4444),
                  side: const BorderSide(color: Color(0xFFF6C6C6)),
                ),
                label: const Text('清空全部日程'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '关于',
          subtitle: '文本日程提取系统 · 纯离线版',
          child: Column(
            children: [
              _infoRow('版本', '2.0.0'),
              _infoRow('数据存储', '本机（SharedPreferences）'),
              _infoRow('提取引擎', '本地规则引擎 + 课表 PDF 坐标解析'),
              _infoRow('网络', '无需联网'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          '提示：本版本不再连接后端，历史版本导入的后端数据不会自动迁移；'
          '如需从旧版迁移，可先在旧版导出 ICS，再用系统日历或分享给本应用查看。',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.6),
        ),
      ],
    );
  }

  Widget _section({
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: const TextStyle(fontSize: 13, color: AppTheme.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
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
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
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
