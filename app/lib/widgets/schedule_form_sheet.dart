import 'package:flutter/material.dart';

import '../models/schedule.dart';
import '../services/local_schedule_store.dart';
import '../services/schedule_validator.dart';
import '../theme/app_theme.dart';
import '../utils/constants.dart';
import '../utils/formatters.dart';

/// 新建 / 编辑日程的底部弹层。
///
/// 保存前先跑本地校验（与原后端 `/api/schedules/validate` 同一套规则），
/// 通过后写入本地日程库。
class ScheduleFormSheet extends StatefulWidget {
  const ScheduleFormSheet({
    super.key,
    required this.store,
    this.schedule,
    this.defaultStart,
    this.defaultEnd,
    this.defaultRemindMinutes = 15,
  });

  final LocalScheduleStore store;
  final Schedule? schedule;
  final DateTime? defaultStart;
  final DateTime? defaultEnd;
  final int defaultRemindMinutes;

  static Future<bool?> show(
    BuildContext context, {
    required LocalScheduleStore store,
    Schedule? schedule,
    DateTime? defaultStart,
    DateTime? defaultEnd,
    int defaultRemindMinutes = 15,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => ScheduleFormSheet(
        store: store,
        schedule: schedule,
        defaultStart: defaultStart,
        defaultEnd: defaultEnd,
        defaultRemindMinutes: defaultRemindMinutes,
      ),
    );
  }

  @override
  State<ScheduleFormSheet> createState() => _ScheduleFormSheetState();
}

class _ScheduleFormSheetState extends State<ScheduleFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _locationController;
  late final TextEditingController _notesController;

  late ScheduleType _type;
  late DateTime _start;
  late DateTime _end;
  late bool _remindEnabled;
  late int _remindMinutes;

  bool _saving = false;
  String? _error;

  bool get _isEditing => widget.schedule != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.schedule;
    final now = DateTime.now();
    final fallbackStart = widget.defaultStart ??
        DateTime(now.year, now.month, now.day, now.hour + 1);
    final fallbackEnd =
        widget.defaultEnd ?? fallbackStart.add(const Duration(hours: 1));

    _titleController = TextEditingController(text: existing?.title ?? '');
    _locationController = TextEditingController(text: existing?.location ?? '');
    _notesController = TextEditingController(text: existing?.notes ?? '');
    _type = existing?.type ?? ScheduleType.task;
    _start = existing?.startTime ?? fallbackStart;
    _end = existing?.endTime ?? fallbackEnd;
    _remindEnabled = existing?.remindEnabled ?? true;
    _remindMinutes = existing?.remindMinutes ?? widget.defaultRemindMinutes;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _locationController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickDateTime({required bool isStart}) async {
    final current = isStart ? _start : _end;
    final date = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: '选择日期',
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
      helpText: '选择时间',
    );
    if (time == null || !mounted) return;

    final value = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    setState(() {
      if (isStart) {
        final duration = _end.difference(_start);
        _start = value;
        // 开始时间调整后，如果结束时间不合法，按原来的时长顺延
        if (!_end.isAfter(_start)) {
          _end = _start.add(duration.isNegative ? const Duration(hours: 1) : duration);
        }
      } else {
        _end = value;
      }
    });
  }

  Future<void> _save() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '请填写标题');
      return;
    }
    if (!_end.isAfter(_start)) {
      setState(() => _error = '结束时间必须晚于开始时间');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final report = validateSchedulePayload(<String, dynamic>{
      'title': title,
      'type': _type.value,
      'start_time': Formatters.isoDateTime(_start),
      'end_time': Formatters.isoDateTime(_end),
      'location': _locationController.text.trim().isEmpty
          ? null
          : _locationController.text.trim(),
      'notes': _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
      'remind_enabled': _remindEnabled,
      'remind_minutes': _remindMinutes,
    });

    if (!report.ok) {
      setState(() {
        _error = report.errors.map((e) => e.toString()).join('\n');
        _saving = false;
      });
      return;
    }

    try {
      final normalized = report.normalized;
      final type = ScheduleType.fromValue(normalized['type']?.toString());
      final start = DateTime.parse(normalized['start_time'].toString());
      final end = DateTime.parse(normalized['end_time'].toString());
      if (_isEditing) {
        await widget.store.update(
          widget.schedule!.copyWith(
            title: normalized['title'].toString(),
            type: type,
            startTime: start,
            endTime: end,
            location: normalized['location'] as String?,
            notes: normalized['notes'] as String?,
            remindEnabled: normalized['remind_enabled'] as bool? ?? true,
            remindMinutes: (normalized['remind_minutes'] as num).toInt(),
          ),
        );
      } else {
        await widget.store.create(
          Schedule(
            id: 0, // 由存储层分配真实 id
            title: normalized['title'].toString(),
            type: type,
            startTime: start,
            endTime: end,
            location: normalized['location'] as String?,
            notes: normalized['notes'] as String?,
            remindEnabled: normalized['remind_enabled'] as bool? ?? true,
            remindMinutes: (normalized['remind_minutes'] as num).toInt(),
            extractedBy: 'manual',
          ),
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _saving = false;
      });
    }
  }

  Future<void> _delete() async {
    final schedule = widget.schedule;
    if (schedule == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除日程'),
        content: Text('确定删除「${schedule.title}」吗？该操作不可撤销。'),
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

    setState(() => _saving = true);
    try {
      await widget.store.delete(schedule.id);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE3E8F2),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Text(
                      _isEditing ? '编辑日程' : '新建日程',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      icon: const Icon(Icons.close, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _titleController,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: '标题',
                    hintText: '例如：高等数学 / 提交操作系统作业3',
                    counterText: '',
                  ),
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<ScheduleType>(
                  initialValue: _type,
                  decoration: const InputDecoration(labelText: '类型'),
                  items: ScheduleType.values
                      .map(
                        (type) => DropdownMenuItem(
                          value: type,
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration:
                                    BoxDecoration(color: type.color, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 8),
                              Text(type.label),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) setState(() => _type = value);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _DateTimeField(
                        label: '开始时间',
                        value: _start,
                        onTap: () => _pickDateTime(isStart: true),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DateTimeField(
                        label: '结束时间',
                        value: _end,
                        onTap: () => _pickDateTime(isStart: false),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '时长 ${_durationLabel()}',
                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _locationController,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: '地点',
                    hintText: '教学楼A301 / 线上',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _notesController,
                  maxLength: 2000,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: '备注',
                    hintText: '任课教师、提交方式、需要携带的物品…',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _remindEnabled,
                  onChanged: (value) => setState(() => _remindEnabled = value),
                  title: const Text('开启提醒', style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    _remindEnabled ? Formatters.leadTime(_remindMinutes) : '到点不会收到通知',
                    style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                ),
                if (_remindEnabled)
                  DropdownButtonFormField<int>(
                    initialValue: _remindMinutes,
                    decoration: const InputDecoration(labelText: '提前提醒'),
                    items: kRemindOptions
                        .map(
                          (option) => DropdownMenuItem(
                            value: option.minutes,
                            child: Text(option.label),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) setState(() => _remindMinutes = value);
                    },
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFECACA)),
                    ),
                    child: Text(
                      _error!,
                      style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B)),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    if (_isEditing)
                      OutlinedButton(
                        onPressed: _saving ? null : _delete,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFEF4444),
                          side: const BorderSide(color: Color(0xFFF6C6C6)),
                          backgroundColor: const Color(0xFFFFF5F5),
                        ),
                        child: const Text('删除'),
                      ),
                    const Spacer(),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(_isEditing ? '保存修改' : '创建日程'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _durationLabel() {
    final minutes = _end.difference(_start).inMinutes;
    if (minutes <= 0) return '时间范围不合法';
    if (minutes % 1440 == 0) return '${minutes ~/ 1440} 天';
    if (minutes % 60 == 0) return '${minutes ~/ 60} 小时';
    return '$minutes 分钟';
  }
}

class _DateTimeField extends StatelessWidget {
  const _DateTimeField({required this.label, required this.value, required this.onTap});

  final String label;
  final DateTime value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: Text(
          '${Formatters.isoDate(value)}  ${Formatters.time(value)}',
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }
}