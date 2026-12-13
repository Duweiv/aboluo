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

  /// 系统通知权限是否已授予（未授权时在开关旁提示）
  bool _permissionGranted = true;

  /// 第 1 周起始日期；null 表示未配置，此时周次一律显示【待确认】
  DateTime? _termStart;
  bool _savingTerm = false;

  /// 节次时间对照表（每行一条，如 `3-4 10:05-10:50`）
  List<PeriodMapEntry> _periodMap = const [];
  bool _savingPeriod = false;

  /// 节次表的编辑模式：显示删除按钮与增改入口
  bool _editingPeriods = false;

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
    final granted = await NotificationService.instance.hasPermission();
    if (!mounted) return;
    setState(() {
      _notifyEnabled = enabled;
      _defaultRemind = remind;
      _permissionGranted = granted;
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
              leading: const Icon(Icons.event_outlined, color: AppTheme.primary),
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
    // 节次表示例直接用当前配置生成，避免说明里的示例与实际不一致
    final exampleEntries = _periodMap.isEmpty ? defaultPeriodEntries : _periodMap;
    final example = exampleEntries.firstWhere(
      (entry) => entry.key.contains('3-4'),
      orElse: () => exampleEntries.first,
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _section(
          title: '学期设置',
          subtitle: '用于把「第 3 周周二」换算成具体日期',
          child: settingsRow(
            title: '第 1 周的周一',
            value: _termStart == null
                ? '未设置'
                : '${_termStart!.month} 月 ${_termStart!.day} 日',
            muted: _termStart == null,
            onTap: _savingTerm ? null : _editTermStart,
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '节次时间对照',
          subtitle: '课表 PDF 只标节次不标钟点，示例：${example.key} → ${example.start}–${example.end}',
          trailing: TextButton(
            onPressed: _savingPeriod
                ? null
                : () => setState(() => _editingPeriods = !_editingPeriods),
            child: Text(_editingPeriods ? '完成' : '编辑'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_periodMap.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    '未自定义：解析课表时自动套用默认作息（长清校区）',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                ),
              // 紧凑两列表：左节次、右时间（右对齐），编辑模式才出现删除
              for (var index = 0; index < _periodMap.length; index++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Text(
                        '第 ${_periodMap[index].key} 节',
                        style: const TextStyle(fontSize: 13),
                      ),
                      const Spacer(),
                      if (_editingPeriods) ...[
                        IconButton(
                          onPressed:
                              _savingPeriod ? null : () => _removePeriodEntry(index),
                          icon: const Icon(Icons.delete_outline,
                              size: 18, color: Color(0xFFEF4444)),
                          tooltip: '删除',
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        '${_periodMap[index].start}–${_periodMap[index].end}',
                        style: const TextStyle(
                            fontSize: 13, color: AppTheme.textMuted),
                      ),
                    ],
                  ),
                ),
              if (_editingPeriods) ...[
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
                title: const Text('日程提醒', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                  _permissionGranted
                      ? '新建/修改日程后会自动重排提醒'
                      : '未授权：请到系统设置开启通知权限',
                  style: TextStyle(
                    fontSize: 12,
                    color: _permissionGranted
                        ? AppTheme.textMuted
                        : const Color(0xFF92400E),
                  ),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('默认提前', style: TextStyle(fontSize: 14)),
                trailing: Text(
                  '${Formatters.leadTime(_defaultRemind)} ›',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w500),
                ),
                onTap: _pickDefaultRemind,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('发送测试通知', style: TextStyle(fontSize: 14)),
                trailing: const Icon(Icons.chevron_right,
                    size: 18, color: Color(0xFFC3C9D6)),
                onTap: _sendTestNotification,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '导出到系统日历',
          subtitle: '可导入系统日历或 Google 日历',
          child: settingsRow(
            title: '导出日程 .ics',
            value: '',
            showChevron: true,
            onTap: _exporting ? null : _exportIcs,
            leading: _exporting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.ios_share_outlined,
                    size: 18, color: AppTheme.textMuted),
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '本地数据',
          subtitle: '日程全部保存在本机；卸载应用前可先导出日程',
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
              _infoRow('版本', '2.1.0'),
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

  /// 可点的设置行：左标题 + 右值与箭头（整行点击）
  Widget settingsRow({
    required String title,
    required String value,
    required VoidCallback? onTap,
    bool muted = false,
    bool showChevron = true,
    Widget? leading,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: Row(
          children: [
            if (leading != null) ...[
              leading,
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontSize: 14),
              ),
            ),
            if (value.isNotEmpty)
              Text(
                value,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: muted ? AppTheme.textMuted : const Color(0xFF1F2937),
                ),
              ),
            if (showChevron)
              const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC3C9D6)),
          ],
        ),
      ),
    );
  }

  Widget _section({
    required String title,
    required String subtitle,
    required Widget child,
    Widget? trailing,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
                const Spacer(),
                if (trailing != null) trailing,
              ],
            ),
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
