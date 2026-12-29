import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/course_exception.dart';
import '../models/schedule.dart';
import '../services/weeks.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 只返回确认后的草稿，写入和刷新由课表与月历共用的入口负责。
class CourseExceptionSheet extends StatefulWidget {
  const CourseExceptionSheet._({
    required this.course,
    required this.sourceWeek,
    required this.termStart,
    required this.periodMap,
    required this.findConflicts,
    required this.existing,
    required this.initialKind,
    required this.makeupOnly,
  });

  final Course course;
  final int sourceWeek;
  final DateTime termStart;
  final Map<int, (String, String)> periodMap;
  final List<Schedule> Function(CourseException draft) findConflicts;
  final CourseException? existing;
  final CourseExceptionKind initialKind;
  final bool makeupOnly;

  static Future<CourseException?> show(
    BuildContext context, {
    required Course course,
    required int sourceWeek,
    required DateTime termStart,
    required Map<int, (String, String)> periodMap,
    required List<Schedule> Function(CourseException draft) findConflicts,
    CourseException? existing,
    CourseExceptionKind initialKind = CourseExceptionKind.move,
    bool makeupOnly = false,
  }) {
    return showModalBottomSheet<CourseException>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => CourseExceptionSheet._(
        course: course,
        sourceWeek: sourceWeek,
        termStart: termStart,
        periodMap: periodMap,
        findConflicts: findConflicts,
        existing: existing,
        initialKind: initialKind,
        makeupOnly: makeupOnly,
      ),
    );
  }

  @override
  State<CourseExceptionSheet> createState() => _CourseExceptionSheetState();
}

class _CourseExceptionSheetState extends State<CourseExceptionSheet> {
  late CourseExceptionKind _kind;
  late int _week, _day, _start, _end;
  late String _room;

  bool get _cancel => _kind == CourseExceptionKind.cancel;
  bool get _makeupOnly => widget.existing == null
      ? widget.makeupOnly
      : widget.existing!.kind == CourseExceptionKind.makeup;

  @override
  void initState() {
    super.initState();
    final change = widget.existing;
    _kind = _makeupOnly
        ? CourseExceptionKind.makeup
        : change?.kind ?? widget.initialKind;
    _week = change?.targetWeek ?? widget.sourceWeek;
    _day = change?.weekday ?? widget.course.weekday;
    _start = change?.startPeriod ?? widget.course.startPeriod;
    _end = change?.endPeriod ?? widget.course.endPeriod;
    _room = change?.location ?? '';
  }

  CourseException get _draft => CourseException(
        id: widget.existing?.id ?? 0,
        courseId: widget.course.id,
        sourceWeek: widget.sourceWeek,
        kind: _kind,
        targetWeek: _cancel ? null : _week,
        weekday: _cancel ? null : _day,
        startPeriod: _cancel ? null : _start,
        endPeriod: _cancel ? null : _end,
        location: _cancel || _room.trim().isEmpty ? null : _room.trim(),
      );

  String? _validate(CourseException draft) {
    if (!_cancel) {
      final start = widget.periodMap[_start]?.$1;
      final end = widget.periodMap[_end]?.$2;
      if (start == null || end == null) return '请选择已设置时间的起止节次';
      if (start.compareTo(end) >= 0) return '结束时间需要晚于开始时间';
    }
    try {
      draft.validate(widget.course);
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  Widget _summary(
      String label, int week, int day, int start, int end, String? room,
      {bool original = false}) {
    final date = weekDate(widget.termStart, week, day);
    final periods = start == end ? '第$start节' : '第$start–$end节';
    final from = widget.periodMap[start]?.$1;
    final to = widget.periodMap[end]?.$2;
    final time = from == null || to == null ? '时间待确认' : '$from–$to';
    final location = room == null || room.trim().isEmpty ? '地点待定' : room;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: original ? AppTheme.textMuted : AppTheme.primary,
            )),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '第$week周 ${Formatters.weekday(date)} · ${Formatters.monthDay(date)}',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('$periods $time · $location',
                  style:
                      const TextStyle(fontSize: 13, color: AppTheme.textMuted)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _picker(String label, int value, Iterable<int> options,
      String Function(int) describe, ValueChanged<int> update) {
    return DropdownButtonFormField<int>(
      key: ValueKey(label),
      initialValue: options.contains(value) ? value : null,
      isExpanded: true,
      menuMaxHeight: 320,
      decoration: InputDecoration(labelText: label),
      items: [
        for (final option in options)
          DropdownMenuItem(
            value: option,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child:
                  Text(describe(option), style: const TextStyle(fontSize: 14)),
            ),
          ),
      ],
      onChanged: (next) {
        if (next != null) setState(() => update(next));
      },
    );
  }

  Widget _pair(Widget first, Widget second) => Row(
        children: [
          Expanded(child: first),
          const SizedBox(width: 10),
          Expanded(child: second),
        ],
      );

  Widget _conflictNotice(List<Schedule> conflicts) {
    const color = Color(0xFF92400E);
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF5E5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('与 ${conflicts.length} 项安排时间冲突',
                style:
                    const TextStyle(color: color, fontWeight: FontWeight.w600)),
            for (final item in conflicts)
              Text(
                  '${Formatters.timeRange(item.startTime, item.endTime)}  ${item.title}',
                  style: const TextStyle(color: color, fontSize: 13)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final course = widget.course;
    final draft = _draft;
    final error = _validate(draft);
    final conflicts = _cancel || error != null
        ? const <Schedule>[]
        : widget.findConflicts(draft);
    final periods = widget.periodMap.keys.where((p) => p > 0).toList()..sort();
    final submit = conflicts.isEmpty ? '确认${_kind.label}' : '仍要${_kind.label}';
    return SafeArea(
      top: false,
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                  child: Text(course.title,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: () => Navigator.pop(context),
                ),
              ]),
              if (!_makeupOnly)
                SegmentedButton<CourseExceptionKind>(
                  expandedInsets: EdgeInsets.zero,
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    selectedBackgroundColor: const Color(0xFFEDF4FF),
                    selectedForegroundColor: AppTheme.primary,
                    side: const BorderSide(color: AppTheme.border),
                  ),
                  segments: [
                    for (final kind in CourseExceptionKind.values)
                      if (widget.existing == null ||
                          kind != CourseExceptionKind.makeup)
                        ButtonSegment(value: kind, label: Text(kind.label)),
                  ],
                  selected: {_kind},
                  onSelectionChanged: (values) =>
                      setState(() => _kind = values.single),
                ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F7FB),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _summary('原安排', widget.sourceWeek, course.weekday,
                        course.startPeriod, course.endPeriod, course.location,
                        original: true),
                    if (!_cancel) ...[
                      const Divider(height: 20),
                      _summary(
                          _kind == CourseExceptionKind.move ? '新安排' : '补课至',
                          _week,
                          _day,
                          _start,
                          _end,
                          draft.location ?? course.location),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (_cancel)
                const Text('仅取消这一次课，其他周次不受影响。')
              else ...[
                if (_kind == CourseExceptionKind.makeup)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('额外增加一次课，已有安排不变。',
                        style:
                            TextStyle(fontSize: 13, color: AppTheme.textMuted)),
                  ),
                _pair(
                  _picker('目标周次', _week, List.generate(kMaxWeek, (i) => i + 1),
                      (week) => '第$week周', (value) => _week = value),
                  _picker('星期', _day, List.generate(7, (i) => i + 1), (day) {
                    final date = weekDate(widget.termStart, _week, day);
                    return '${Formatters.weekday(date)}  ${date.month}/${date.day}';
                  }, (value) => _day = value),
                ),
                const SizedBox(height: 12),
                _pair(
                  _picker('起始节', _start, periods,
                      (p) => '第$p节  ${widget.periodMap[p]!.$1}', (value) {
                    // 调整起始节时尽量保留原来连上的节数。
                    final last = value + (_end - _start);
                    _start = value;
                    _end = periods.contains(last) ? last : value;
                  }),
                  _picker(
                      '结束节',
                      _end,
                      periods.where((p) => p >= _start),
                      (p) => '第$p节  ${widget.periodMap[p]!.$2}',
                      (value) => _end = value),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: _room,
                  maxLength: 100,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: '教室（留空沿用原安排）',
                    counterText: '',
                  ),
                  onChanged: (value) => setState(() => _room = value),
                ),
                if (conflicts.isNotEmpty) _conflictNotice(conflicts),
              ],
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error,
                      style: const TextStyle(
                          fontSize: 13, color: AppTheme.textMuted)),
                ),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor:
                      _cancel ? const Color(0xFFBA3434) : AppTheme.primary,
                ),
                onPressed:
                    error != null ? null : () => Navigator.pop(context, draft),
                child: Text(submit),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
