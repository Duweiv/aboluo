import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/cache_service.dart';
import '../services/export_service.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import '../theme/app_theme.dart';
import '../utils/constants.dart';
import '../utils/formatters.dart';

/// 设置页：后端地址、通知、默认提醒、ICS 导出、缓存。
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.api,
    required this.baseUrl,
    required this.onBaseUrlChanged,
    required this.onOwnerKeyChanged,
    required this.scheduleCount,
    this.llmEnabled = false,
    this.version = '',
    this.onDataChanged,
  });

  final ApiClient api;
  final String baseUrl;
  final ValueChanged<String> onBaseUrlChanged;

  /// 空间码变更回调：多人共用后端时用它区分数据归属
  final ValueChanged<String> onOwnerKeyChanged;
  final int scheduleCount;
  final bool llmEnabled;
  final String version;
  final Future<void> Function()? onDataChanged;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlController;
  late final TextEditingController _ownerKeyController;

  bool _testing = false;
  String? _testMessage;
  bool _testOk = false;

  bool _notifyEnabled = true;
  int _defaultRemind = 15;
  DateTime? _syncedAt;

  bool _exporting = false;
  bool _savingUrl = false;
  bool _savingOwner = false;

  /// 第 1 周起始日期（后端保存）；null 表示未配置，此时周次一律显示【待确认】
  DateTime? _termStart;
  bool _savingTerm = false;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.baseUrl);
    _ownerKeyController = TextEditingController();
    _loadPreferences();
    _loadOwnerKey();
    _loadTermStart();
  }

  /// 读取本机保存的空间码（为空表示 default 空间）
  Future<void> _loadOwnerKey() async {
    final saved = await SettingsService.loadOwnerKey();
    if (!mounted) return;
    _ownerKeyController.text = saved;
  }

  /// 保存空间码：切完必须重新拉数据，否则看到的还是上一个空间的日程
  Future<void> _saveOwnerKey() async {
    final raw = _ownerKeyController.text.trim();
    if (raw.isNotEmpty && !RegExp(r'^[A-Za-z0-9_-]{4,64}$').hasMatch(raw)) {
      _snack('空间码格式不对：只允许 4-64 位字母、数字、下划线或连字符');
      return;
    }
    setState(() => _savingOwner = true);
    await SettingsService.saveOwnerKey(raw);
    if (!mounted) return;
    setState(() => _savingOwner = false);
    widget.onOwnerKeyChanged(raw);
    widget.api.ownerKey = raw;
    _snack(raw.isEmpty ? '已切回默认空间（不带头）' : '空间码已保存，正在刷新数据');
    await widget.onDataChanged?.call();
  }

  /// 读取"第 1 周起始日期"：失败不打扰用户，按"未配置"处理
  Future<void> _loadTermStart() async {
    try {
      final settings = await widget.api.settings();
      if (!mounted) return;
      setState(() => _termStart = settings.termStartDate);
    } on ApiException {
      // 后端离线时保持 null，界面自然显示【待确认】
    }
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
    try {
      final updated = await widget.api.updateTermStart(picked);
      if (!mounted) return;
      setState(() => _termStart = updated.termStartDate);
      _snack('已保存第 1 周起始日期');
    } on ApiException catch (error) {
      if (!mounted) return;
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _savingTerm = false);
    }
  }

  Future<void> _clearTermStart() async {
    setState(() => _savingTerm = true);
    try {
      await widget.api.updateTermStart(null);
      if (!mounted) return;
      setState(() => _termStart = null);
      _snack('已清除，周次日期将显示为【待确认】');
    } on ApiException catch (error) {
      if (!mounted) return;
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _savingTerm = false);
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    _ownerKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    final enabled = await SettingsService.loadNotifyEnabled();
    final remind = await SettingsService.loadDefaultRemind();
    final syncedAt = await CacheService.syncedAt();
    if (!mounted) return;
    setState(() {
      _notifyEnabled = enabled;
      _defaultRemind = remind;
      _syncedAt = syncedAt;
    });
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    try {
      final meta = await widget.api.meta();
      final ok = await widget.api.health();
      setState(() {
        _testOk = ok;
        _testMessage = ok
            ? '连接成功：${meta.appName} v${meta.version}（${meta.llmEnabled ? '大模型已启用' : '本地规则提取'}）'
            : '后端返回异常状态';
      });
    } on ApiException catch (error) {
      setState(() {
        _testOk = false;
        _testMessage = error.message;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _saveBaseUrl() async {
    final raw = _urlController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _testOk = false;
        _testMessage = '请填写后端地址，例如 http://192.168.1.10:8000';
      });
      return;
    }
    final normalized = ApiClient.normalizeBaseUrl(raw);
    setState(() => _savingUrl = true);
    await SettingsService.saveBaseUrl(normalized);
    if (!mounted) return;
    setState(() => _savingUrl = false);
    _urlController.text = normalized;
    widget.onBaseUrlChanged(normalized);
    await _testConnection();
    await _refreshData();
  }

  Future<void> _refreshData() async {
    final callback = widget.onDataChanged;
    if (callback != null) await callback();
    final syncedAt = await CacheService.syncedAt();
    if (!mounted) return;
    setState(() => _syncedAt = syncedAt);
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
      await _refreshData();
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

  Future<void> _exportIcs() async {
    setState(() => _exporting = true);
    try {
      final bytes = await widget.api.exportIcs();
      final file = await ExportService.exportAndShare(bytes);
      if (!mounted) return;
      _snack('已导出 ${bytes.length ~/ 1024} KB：${file.path.split('/').last}');
    } on ApiException catch (error) {
      _snack(error.message);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _clearCache() async {
    await CacheService.clear();
    await _loadPreferences();
    _snack('本地缓存已清除');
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
          title: '后端地址',
          subtitle: '模拟器用 10.0.2.2，真机请填电脑的局域网 IP',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  hintText: 'http://192.168.1.10:8000',
                  prefixIcon: Icon(Icons.link, size: 18),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _savingUrl ? null : _saveBaseUrl,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('保存并测试'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: _testing
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_tethering, size: 18),
                      label: const Text('测试连接'),
                    ),
                  ),
                ],
              ),
              if (_testMessage != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _testOk ? const Color(0xFFF0FDF4) : const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _testOk ? const Color(0xFFBBF7D0) : const Color(0xFFFECACA),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _testOk ? Icons.check_circle_outline : Icons.error_outline,
                        size: 15,
                        color: _testOk ? const Color(0xFF166534) : const Color(0xFF991B1B),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _testMessage!,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color:
                                _testOk ? const Color(0xFF166534) : const Color(0xFF991B1B),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '空间码',
          subtitle: '多人共用同一个后端时，用空间码区分"这是谁的日程"',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _ownerKeyController,
                autocorrect: false,
                decoration: const InputDecoration(
                  hintText: '留空 = 默认空间；填别人的码 = 切到对方空间',
                  prefixIcon: Icon(Icons.key_outlined, size: 18),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '网页端打开「空间码」按钮即可看到同一串码，换手机/换浏览器时把它填进来就能找回自己的日程。',
                style: TextStyle(fontSize: 12, height: 1.6, color: AppTheme.textMuted),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _savingOwner ? null : _saveOwnerKey,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('保存并刷新'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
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
          title: '提醒通知',
          subtitle: '依赖系统本地通知，无需后台常驻',
          child: Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _notifyEnabled,
                onChanged: _toggleNotify,
                title: const Text('开启日程提醒', style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  '修改日程后会自动重排提醒',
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
          subtitle: '生成标准 ICS 文件，可导入 iOS/安卓/Google 日历',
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
          title: '本地缓存',
          subtitle: '断网时仍可查看最近一次同步的日程',
          child: Column(
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('已缓存日程', style: TextStyle(fontSize: 13)),
                trailing: Text(
                  '${widget.scheduleCount} 条',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('上次同步', style: TextStyle(fontSize: 13)),
                trailing: Text(
                  Formatters.updatedAt(_syncedAt),
                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: _clearCache,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('清除缓存'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _section(
          title: '关于',
          subtitle: '文本日程提取系统 · Flutter 客户端',
          child: Column(
            children: [
              _infoRow('客户端版本', '1.0.0'),
              _infoRow('后端版本', widget.version.isEmpty ? '未知' : 'v${widget.version}'),
              _infoRow('提取引擎', widget.llmEnabled ? '大模型 + 规则兜底' : '本地规则引擎'),
              _infoRow('接口地址', widget.baseUrl),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          '提示：网页端（Vue + FullCalendar）与 App 使用同一套后端接口，'
          '两端数据实时一致；网页端提醒依赖浏览器标签页保持打开，App 端使用系统通知。',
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