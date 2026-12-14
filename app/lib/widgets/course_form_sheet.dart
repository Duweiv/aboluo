import 'package:flutter/material.dart';

import '../models/course.dart';
import '../services/course_store.dart';
import '../services/weeks.dart';
import '../theme/app_theme.dart';
import '../utils/constants.dart';
import '../utils/formatters.dart';

/// 新建 / 编辑课程的底部弹层。
///
/// 课程 = 星期 + 节次区间 + 周次集合；起止时刻由节次对照表展示，
/// 不在表单里单独编辑（改作息设置即可全局生效）。
class CourseFormSheet extends StatefulWidget {
  const CourseFormSheet({
    super.key,
    required this.store,
    required this.periodMap,
    this.course,
    this.prefillWeekday,
    this.prefillPeriod,
    this.defaultRemindMinutes = 15,
  });

  final CourseStore store;

  /// 节次对照表（决定节次下拉选项与时间展示）
  final Map<int, (String, String)> periodMap;

  /// 编辑已有课程；为 null 时是新建
  final Course? course;

  /// 从课表空格子进入时的预填值
  final int? prefillWeekday;
  final int? prefillPeriod;

  final int defaultRemindMinutes;

  static Future<bool?> show(
    BuildContext context, {
    required CourseStore store,
    required Map<int, (String, String)> periodMap,
    Course? course,
    int? prefillWeekday,
    int? prefillPeriod,
    int defaultRemindMinutes = 15,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => CourseFormSheet(
        store: store,
        periodMap: periodMap,
        course: course,
        prefillWeekday: prefillWeekday,
        prefillPeriod: prefillPeriod,
        defaultRemindMinutes: defaultRemindMinutes,
      ),
    );
  }

  @override
  State<CourseFormSheet> createState() => _CourseFormSheetState();
}

class _CourseFormSheetState extends State<CourseFormSheet> {
  late final TextEditingController _titleController;
  late final TextEditingController _locationController;
  late final TextEditingController _teacherController;
  late final TextEditingController _weeksController;

  static const List<String> _weekdayLabels = [
    '周一', '周二', '周三', '周四', '周五', '周六', '周日',
  ];

  late int _weekday;
  late int _startPeriod;
  late int _endPeriod;
  late bool _remindEnabled;
  late int _remindMinutes;

  bool _saving = false;
  String? _error;

  bool get _isEditing => widget.course != null;

  List<int> get _periodOptions => widget.periodMap.keys.toList()..sort();

  @override
  void initState() {
    super.initState();
    final existing = widget.course;
    final options = widget.periodMap.keys.toList()..sort();
    final fallbackPeriod =
        options.isNotEmpty ? options.first : (widget.prefillPeriod ?? 1);

    _titleController = TextEditingController(text: existing?.title ?? '');
    _locationController = TextEditingController(text: existing?.location ?? '');
    _teacherController = TextEditingController(text: existing?.teacher ?? '');
    final weeksText = existing?.weeksText.isNotEmpty == true
        ? existing!.weeksText
        : (existing?.weeksSpec.text ?? '');
    _weeksController = TextEditingController(text: weeksText);
    _weekday = existing?.weekday ?? widget.prefillWeekday ?? DateTime.now().weekday;
    _startPeriod = existing?.startPeriod ?? widget.prefillPeriod ?? fallbackPeriod;
    _endPeriod = existing?.endPeriod ?? widget.prefillPeriod ?? fallbackPeriod;
    _remindEnabled = existing?.remindEnabled ?? true;
    _remindMinutes = existing?.remindMinutes ?? widget.defaultRemindMinutes;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _locationController.dispose();
    _teacherController.dispose();
    _weeksController.dispose();
    super.dispose();
  }

  /// 当前输入的周次解析结果（实时预览）
  WeekSpec get _parsedWeeks => parseWeeks(_weeksController.text);

  String _periodLabel(int period) {
    final entry = widget.periodMap[period];
    if (entry == null) return '第$period节';
    return '第$period节 ${entry.$1}-${entry.$2}';
  }

  // 收起时只显示节次，展开菜单中仍可核对具体时间。
  List<Widget> _selectedPeriodLabels(BuildContext context) => [
    for (final period in _periodOptions)
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          '第$period节',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13),
        ),
      ),
  ];

  Future<void> _save() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '请填写课程名');
      return;
    }
    if (_parsedWeeks.isEmpty) {
      setState(() => _error = '周次无法解析，示例：1-16周 / 2-16双周 / 1,3,5周');
      return;
    }
    if (_endPeriod < _startPeriod) {
      setState(() => _error = '结束节不能早于起始节');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      if (_isEditing) {
        await widget.store.update(
          widget.course!.copyWith(
            title: title,
            weekday: _weekday,
            startPeriod: _startPeriod,
            endPeriod: _endPeriod,
            weeksSpec: _parsedWeeks,
            weeksText: _parsedWeeks.label(),
            location: _locationController.text.trim(),
            teacher: _teacherController.text.trim(),
            remindEnabled: _remindEnabled,
            remindMinutes: _remindMinutes,
          ),
        );
      } else {
        await widget.store.create(Course(
          id: 0, // 由存储层分配真实 id
          title: title,
          weekday: _weekday,
          startPeriod: _startPeriod,
          endPeriod: _endPeriod,
          weeksSpec: _parsedWeeks,
          weeksText: _parsedWeeks.label(),
          location: _locationController.text.trim().isEmpty
              ? null
              : _locationController.text.trim(),
          teacher: _teacherController.text.trim().isEmpty
              ? null
              : _teacherController.text.trim(),
          remindEnabled: _remindEnabled,
          remindMinutes: _remindMinutes,
        ));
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
    final course = widget.course;
    if (course == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除课程'),
        content: Text('确定删除「${course.title}」吗？整门课（所有周次）都会移除，不可恢复。'),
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
      await widget.store.delete(course.id);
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
    final spec = _parsedWeeks;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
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
                    _isEditing ? '编辑课程' : '新建课程',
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
                maxLength: 100,
                decoration: const InputDecoration(
                  labelText: '课程名',
                  hintText: '例如：高等数学',
                  counterText: '',
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              const Text('星期', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var day = 1; day <= 7; day++)
                    ChoiceChip(
                      label: Text(_weekdayLabels[day - 1]),
                      selected: _weekday == day,
                      onSelected: (_) => setState(() => _weekday = day),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      isExpanded: true,
                      selectedItemBuilder: _selectedPeriodLabels,
                      initialValue: _periodOptions.contains(_startPeriod)
                          ? _startPeriod
                          : _periodOptions.firstOrNull,
                      decoration: const InputDecoration(labelText: '起始节'),
                      items: _periodOptions
                          .map((period) => DropdownMenuItem(
                                value: period,
                                child: Text(
                                  _periodLabel(period),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ))
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setState(() {
                          _startPeriod = value;
                          if (_endPeriod < _startPeriod) _endPeriod = _startPeriod;
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      isExpanded: true,
                      selectedItemBuilder: _selectedPeriodLabels,
                      initialValue: _periodOptions.contains(_endPeriod)
                          ? _endPeriod
                          : _periodOptions.firstOrNull,
                      decoration: const InputDecoration(labelText: '结束节'),
                      items: _periodOptions
                          .map((period) => DropdownMenuItem(
                                value: period,
                                child: Text(
                                  _periodLabel(period),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ))
                          .toList(),
                      onChanged: (value) {
                        if (value != null) setState(() => _endPeriod = value);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _weeksController,
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: '周次',
                  hintText: '1-16周 / 2-16双周 / 1,3,5周',
                  counterText: '',
                ),
                onChanged: (_) => setState(() {}),
              ),
              Text(
                spec.isEmpty ? '无法解析周次，请检查格式' : '已识别：${spec.label()}（${spec.parityLabel}，共 ${spec.weeks.length} 周）',
                style: TextStyle(
                  fontSize: 12,
                  color: spec.isEmpty ? const Color(0xFF991B1B) : AppTheme.textMuted,
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _locationController,
                maxLength: 100,
                decoration: const InputDecoration(
                  labelText: '地点',
                  hintText: '教学楼A301 / 线上',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _teacherController,
                maxLength: 50,
                decoration: const InputDecoration(
                  labelText: '教师（可选）',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _remindEnabled,
                onChanged: (value) => setState(() => _remindEnabled = value),
                title: const Text('课前提醒', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                  _remindEnabled ? Formatters.leadTime(_remindMinutes) : '上课前不会收到通知',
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
                      child: const Text('删除课程'),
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
                        : Text(_isEditing ? '保存修改' : '创建课程'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
