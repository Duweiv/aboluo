import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/extraction.dart';
import '../services/docx_reader.dart';
import '../services/local_schedule_store.dart';
import '../services/local_settings_store.dart';
import '../services/rule_extractor.dart';
import '../services/timetable_core.dart';
import '../services/timetable_parser.dart';
import '../services/weeks.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 提取页：粘贴文本或选择本地文件 → 预览候选项 → 勾选入库。
///
/// 纯离线版：文本走本地规则引擎；教务系统课表 PDF 走坐标解析，
/// 解析出"待核对表格"后确认再展开导入。
class ExtractScreen extends StatefulWidget {
  const ExtractScreen({
    super.key,
    required this.store,
    required this.termStartLoader,
    required this.onSaved,
  });

  final LocalScheduleStore store;

  /// 读取"第 1 周起始日期"（学期设置里配置）
  final Future<DateTime?> Function() termStartLoader;

  /// 入库成功后通知外层刷新日历
  final Future<void> Function() onSaved;

  @override
  State<ExtractScreen> createState() => _ExtractScreenState();
}

enum _InputMode { text, file }

class _ExtractScreenState extends State<ExtractScreen> {
  final TextEditingController _textController = TextEditingController();

  _InputMode _mode = _InputMode.text;
  DateTime _baseDate = DateTime.now();
  PlatformFile? _pickedFile;
  bool _timetableMode = false;

  // 文本/普通文件提取结果
  ExtractionResult? _result;
  final Set<int> _selected = {};

  // 课表解析结果
  TimetableParse? _timetable;

  bool _busy = false;
  bool _saving = false;
  bool _importing = false;
  String? _error;

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  bool get _isPdf =>
      _pickedFile?.extension?.toLowerCase() == 'pdf' ||
      (_pickedFile?.name.toLowerCase().endsWith('.pdf') ?? false);

  bool get _canRun {
    if (_busy) return false;
    if (_mode == _InputMode.file) return _pickedFile != null;
    return _textController.text.trim().isNotEmpty;
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['txt', 'docx', 'pdf'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      if (file.size > 8 * 1024 * 1024) {
        setState(() => _error = '文件超过 8MB，请拆分后再处理');
        return;
      }
      setState(() {
        _pickedFile = file;
        _timetableMode = file.extension?.toLowerCase() == 'pdf';
        _error = null;
        _result = null;
        _timetable = null;
      });
    } on Exception catch (error) {
      setState(() => _error = '选择文件失败：$error');
    }
  }

  Future<void> _pickBaseDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _baseDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: '缺省日期（文本中没有写年份/日期时使用）',
    );
    if (picked != null && mounted) {
      setState(() => _baseDate = picked);
    }
  }

  /// 读取选中文件的字节
  Future<Uint8List?> _fileBytes(PlatformFile file) async {
    if (file.bytes != null) return file.bytes;
    if (file.path == null) return null;
    return File(file.path!).readAsBytes();
  }

  /// 按文件类型提取纯文本（txt / docx 解包 / pdf 走 PDFium）
  Future<String?> _extractFileText(PlatformFile file, Uint8List bytes) async {
    final extension = file.extension?.toLowerCase() ??
        (file.name.contains('.') ? file.name.split('.').last.toLowerCase() : '');
    switch (extension) {
      case 'txt':
        // utf8 优先；无法按 utf8 还原时宽松解码，不丢内容
        return utf8.decode(bytes, allowMalformed: true);
      case 'docx':
        return extractDocxText(bytes);
      case 'pdf':
        return extractPdfText(bytes);
      default:
        return utf8.decode(bytes, allowMalformed: true);
    }
  }

  Future<void> _run({required bool save}) async {
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _timetable = null;
      _selected.clear();
    });

    try {
      if (_mode == _InputMode.file && _isPdf && _timetableMode) {
        await _parseTimetable();
        return;
      }

      final String text;
      if (_mode == _InputMode.file) {
        final file = _pickedFile;
        if (file == null) return;
        final bytes = await _fileBytes(file);
        if (bytes == null) {
          setState(() {
            _error = '无法读取文件内容';
            _busy = false;
          });
          return;
        }
        final extracted = await _extractFileText(file, bytes);
        if (extracted == null || extracted.trim().isEmpty) {
          setState(() {
            _error = file.extension?.toLowerCase() == 'pdf'
                ? '该 PDF 没有可提取的文本层（可能是扫描件），扫描件需先 OCR'
                : '文件内容为空';
            _busy = false;
          });
          return;
        }
        text = extracted;
      } else {
        text = _textController.text;
      }

      final stopwatch = Stopwatch()..start();
      final (items, warnings) = extractWithRules(text, baseDate: _baseDate);
      stopwatch.stop();

      if (save) {
        final (created, errors) = await widget.store.bulkCreate(items);
        if (!mounted) return;
        setState(() => _busy = false);
        if (errors.isNotEmpty) {
          setState(() => _error = '有 ${errors.length} 条未能保存：${errors.first}');
        }
        _snack('已提取并保存 $created 条日程');
        await widget.onSaved();
        return;
      }

      if (!mounted) return;
      setState(() {
        _result = ExtractionResult(
          items: items,
          rejected: const [],
          warnings: warnings,
          stats: ExtractionStats(
            engine: 'heuristic',
            elapsedMs: stopwatch.elapsedMilliseconds,
            inputChars: text.length,
          ),
        );
        _selected.addAll(List.generate(items.length, (index) => index));
        _busy = false;
        if (items.isEmpty) {
          _error = '没有识别到日程，请确认文本中包含日期或时间信息';
        }
      });
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _busy = false;
      });
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '处理失败：$error';
        _busy = false;
      });
    }
  }

  /// 课表 PDF 解析：按坐标还原星期列，输出"待核对表格"
  Future<void> _parseTimetable() async {
    final file = _pickedFile;
    if (file == null) return;
    final bytes = await _fileBytes(file);
    if (bytes == null) {
      setState(() {
        _error = '无法读取文件内容';
        _busy = false;
      });
      return;
    }

    final periodMap = await LocalSettingsStore.resolvePeriodMap();
    try {
      final parse = await parseTimetablePdf(bytes, periodMap);
      if (!mounted) return;
      setState(() {
        _timetable = parse;
        _busy = false;
        _error = parse.rows.isEmpty ? '没有解析出任何课程，请确认这是教务系统导出的课表 PDF' : null;
      });
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '课表解析失败：$error';
        _busy = false;
      });
    }
  }

  /// 把核对过的课表行展开导入（周次 × 星期 × 钟点 → 一条条日程）
  Future<void> _importTimetable() async {
    final parse = _timetable;
    if (parse == null || parse.rows.isEmpty) return;

    setState(() {
      _importing = true;
      _error = null;
    });

    try {
      final termStart = await widget.termStartLoader();
      final rows = parse.rows.map(_toRowInput).toList();
      final outcome = await widget.store.importTimetableRows(
        rows,
        termStart: termStart,
        sourceFilename: _pickedFile?.name,
      );
      if (!mounted) return;
      setState(() => _importing = false);

      final skipSummary = outcome.skipped.isEmpty
          ? ''
          : '；跳过 ${outcome.skipped.length} 项（${outcome.skipped.map((e) => e.reason).toSet().join('、')}）';
      _snack(
        '导入完成：新增 ${outcome.created} 条，重复 ${outcome.duplicates} 条$skipSummary',
      );
      setState(() {
        _timetable = null;
        _pickedFile = null;
      });
      await widget.onSaved();
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _importing = false;
      });
    }
  }

  /// 把解析结果转成导入输入（周次优先用文本解析，缺文本时退回起止周 + 单双）
  TimetableRowInput _toRowInput(TimetableRow row) {
    WeekSpec? spec;
    if (row.weeksText.isNotEmpty) {
      spec = parseWeeks(row.weeksText);
      if (spec.isEmpty) spec = null;
    }
    if (spec == null && row.weekStart != null && row.weekEnd != null) {
      final paritySuffix = row.weekParity == 'odd'
          ? '(单)'
          : row.weekParity == 'even'
              ? '(双)'
              : '';
      spec = parseWeeks('${row.weekStart}-${row.weekEnd}周$paritySuffix');
      if (spec.isEmpty) spec = null;
    }
    return TimetableRowInput(
      title: row.title,
      weekday: row.weekday,
      weeksSpec: spec,
      weeksText: row.weeksText,
      startTime: row.startTime,
      endTime: row.endTime,
      location: row.location,
      teacher: row.teacher,
      teachingClass: row.teachingClass,
    );
  }

  Future<void> _saveSelected() async {
    final result = _result;
    if (result == null || _selected.isEmpty) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final drafts = _selected.map((index) => result.items[index]).toList();
      final (created, errors) = await widget.store.bulkCreate(drafts);
      if (!mounted) return;
      _snack('已保存 $created 条日程');
      setState(() {
        _result = null;
        _selected.clear();
        _saving = false;
        if (errors.isNotEmpty) _error = '有 ${errors.length} 条未能保存：${errors.first}';
      });
      await widget.onSaved();
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _saving = false;
      });
    }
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
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Text('提取日程',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    _EngineBadge(),
                  ],
                ),
                const SizedBox(height: 12),
                SegmentedButton<_InputMode>(
                  segments: const [
                    ButtonSegment(
                      value: _InputMode.text,
                      label: Text('粘贴文本'),
                      icon: Icon(Icons.text_snippet_outlined, size: 16),
                    ),
                    ButtonSegment(
                      value: _InputMode.file,
                      label: Text('选择文件'),
                      icon: Icon(Icons.upload_file_outlined, size: 16),
                    ),
                  ],
                  selected: {_mode},
                  showSelectedIcon: false,
                  onSelectionChanged: (value) {
                    setState(() {
                      _mode = value.first;
                      _error = null;
                    });
                  },
                ),
                const SizedBox(height: 12),
                if (_mode == _InputMode.text)
                  TextField(
                    controller: _textController,
                    minLines: 6,
                    maxLines: 10,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      hintText: '粘贴课程表、作业通知、会议安排……\n'
                          '例如：\n高等数学 周一 第3-4节 教学楼A301\n'
                          '操作系统作业3 截止 11月20日 23:59',
                    ),
                  )
                else ...[
                  _FilePickerBox(
                    file: _pickedFile,
                    onPick: _pickFile,
                    onClear: () => setState(() {
                      _pickedFile = null;
                      _timetable = null;
                      _timetableMode = false;
                    }),
                  ),
                  if (_isPdf && _pickedFile != null) ...[
                    const SizedBox(height: 10),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _timetableMode,
                      onChanged: (value) => setState(() {
                        _timetableMode = value;
                        _timetable = null;
                        _result = null;
                      }),
                      title: const Text('按教务课表解析', style: TextStyle(fontSize: 13)),
                      subtitle: const Text(
                        '教务系统导出的 7 列网格课表；关闭则按普通文本提取',
                        style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                    ),
                  ],
                ],
                if (_mode == _InputMode.text || !_timetableMode) ...[
                  const SizedBox(height: 10),
                  InkWell(
                    onTap: _pickBaseDate,
                    borderRadius: BorderRadius.circular(10),
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: '基准日期',
                        helperText: '文本里没写年份/日期时，用它补全',
                      ),
                      child: Row(
                        children: [
                          Text(
                            Formatters.fullDateWithWeek(_baseDate),
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                          const Spacer(),
                          const Icon(Icons.calendar_today_outlined,
                              size: 16, color: AppTheme.textMuted),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _canRun ? () => _run(save: false) : null,
                        icon: _busy
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Icon(
                                _isPdf && _timetableMode
                                    ? Icons.table_view
                                    : Icons.auto_awesome,
                                size: 18,
                              ),
                        label: Text(_isPdf && _timetableMode ? '解析课表' : '提取预览'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: (_canRun && !(_isPdf && _timetableMode))
                            ? () => _run(save: true)
                            : null,
                        icon: const Icon(Icons.playlist_add_check, size: 18),
                        label: const Text('提取并保存'),
                      ),
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  _ErrorBox(message: _error!),
                ],
              ],
            ),
          ),
        ),
        if (_result != null) ...[
          const SizedBox(height: 12),
          _ResultCard(
            result: _result!,
            selected: _selected,
            saving: _saving,
            onToggle: (index) {
              setState(() {
                if (!_selected.remove(index)) _selected.add(index);
              });
            },
            onToggleAll: () {
              setState(() {
                if (_selected.length == _result!.items.length) {
                  _selected.clear();
                } else {
                  _selected
                    ..clear()
                    ..addAll(List.generate(_result!.items.length, (index) => index));
                }
              });
            },
            onRemove: (index) {
              setState(() {
                final items = [..._result!.items]..removeAt(index);
                _result = ExtractionResult(
                  items: items,
                  rejected: _result!.rejected,
                  warnings: _result!.warnings,
                  stats: _result!.stats,
                );
                _selected.clear();
                _selected.addAll(List.generate(items.length, (index) => index));
              });
            },
            onSave: _saveSelected,
          ),
        ],
        if (_timetable != null) ...[
          const SizedBox(height: 12),
          _TimetableCard(
            parse: _timetable!,
            importing: _importing,
            onImport: _importTimetable,
          ),
        ],
        const SizedBox(height: 16),
        const Text(
          '说明：全部处理都在本机完成，无需联网。粘贴文本用本地规则引擎'
          '（正则 + 节次表），复杂通知可能需要人工微调；教务课表 PDF 请开启'
          '「按教务课表解析」，节次时间已内置默认作息（长清校区），可在'
          '「设置 → 学期设置」里修改；另需设置第 1 周周一，否则周次显示【待确认】。',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.6),
        ),
      ],
    );
  }
}

class _EngineBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.textMuted.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        '本地规则 · 离线',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
      ),
    );
  }
}

class _FilePickerBox extends StatelessWidget {
  const _FilePickerBox({
    required this.file,
    required this.onPick,
    required this.onClear,
  });

  final PlatformFile? file;
  final VoidCallback onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (file != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF5F7FD),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.description_outlined, size: 18, color: AppTheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    file!.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${(file!.size / 1024).toStringAsFixed(1)} KB',
                    style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                  ),
                ],
              ),
            ),
            TextButton(onPressed: onClear, child: const Text('移除')),
          ],
        ),
      );
    }

    return InkWell(
      onTap: onPick,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFAFBFF),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFC9D4EA), style: BorderStyle.solid),
        ),
        child: Column(
          children: [
            const Icon(Icons.cloud_upload_outlined, size: 30, color: AppTheme.primary),
            const SizedBox(height: 8),
            const Text(
              '点击选择文件',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 3),
            const Text(
              '支持 .txt / .docx / .pdf（≤ 8MB），全部本地处理',
              style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 15, color: Color(0xFF991B1B)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B), height: 1.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.result,
    required this.selected,
    required this.saving,
    required this.onToggle,
    required this.onToggleAll,
    required this.onRemove,
    required this.onSave,
  });

  final ExtractionResult result;
  final Set<int> selected;
  final bool saving;
  final ValueChanged<int> onToggle;
  final VoidCallback onToggleAll;
  final ValueChanged<int> onRemove;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final allSelected = selected.length == result.items.length && result.items.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '识别到 ${result.items.length} 条',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 8),
                Text(
                  '${result.stats.engineLabel} · ${result.stats.elapsedMs}ms',
                  style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
                const Spacer(),
                if (result.items.isNotEmpty)
                  TextButton(
                    onPressed: onToggleAll,
                    child: Text(allSelected ? '取消全选' : '全选'),
                  ),
              ],
            ),
            if (result.warnings.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: result.warnings
                      .map((warning) => Text(
                            '· $warning',
                            style: const TextStyle(fontSize: 11, color: Color(0xFF92400E)),
                          ))
                      .toList(),
                ),
              ),
            for (var index = 0; index < result.items.length; index++)
              _DraftRow(
                draft: result.items[index],
                checked: selected.contains(index),
                onToggle: () => onToggle(index),
                onRemove: () => onRemove(index),
              ),
            if (result.items.isNotEmpty) ...[
              const SizedBox(height: 10),
              FilledButton(
                onPressed: saving || selected.isEmpty ? null : onSave,
                child: saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : Text('保存选中的 ${selected.length} 条日程'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DraftRow extends StatelessWidget {
  const _DraftRow({
    required this.draft,
    required this.checked,
    required this.onToggle,
    required this.onRemove,
  });

  final ScheduleDraft draft;
  final bool checked;
  final VoidCallback onToggle;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onToggle,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: checked,
              onChanged: (_) => onToggle(),
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    draft.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      Text(
                        draft.type.label,
                        style: TextStyle(
                          fontSize: 11,
                          color: draft.type.color,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${Formatters.monthDay(draft.startTime)} '
                        '${Formatters.timeRange(draft.startTime, draft.endTime)}',
                        style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                      if (draft.location != null && draft.location!.isNotEmpty)
                        Text(
                          draft.location!,
                          style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onRemove,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 16, color: AppTheme.textMuted),
              tooltip: '从预览中移除',
            ),
          ],
        ),
      ),
    );
  }
}

/// 课表核对表格：确认后再展开导入。
class _TimetableCard extends StatelessWidget {
  const _TimetableCard({
    required this.parse,
    required this.importing,
    required this.onImport,
  });

  final TimetableParse parse;
  final bool importing;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final importable =
        parse.rows.where((row) => row.startTime != null && row.endTime != null).length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '解析出 ${parse.rows.length} 门课（${parse.pageCount} 页 / ${parse.fragmentCount} 个片段）',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            if (parse.warnings.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 8, bottom: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: parse.warnings
                      .map((warning) => Text(
                            '· $warning',
                            style: const TextStyle(fontSize: 11, color: Color(0xFF92400E)),
                          ))
                      .toList(),
                ),
              ),
            for (final row in parse.rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        row.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Expanded(
                      flex: 4,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${row.weekdayLabel} · ${row.periodLabel}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (row.startTime != null && row.endTime != null)
                                '${row.startTime}-${row.endTime}'
                              else
                                '时间【待确认】',
                              row.weeksText.isEmpty ? '周次【待确认】' : row.weeksText,
                              if (row.location != null && row.location!.isNotEmpty) row.location!,
                              if (row.teacher != null && row.teacher!.isNotEmpty) row.teacher!,
                            ].join(' · '),
                            style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                          ),
                          if (row.pending.isNotEmpty)
                            Text(
                              '待确认：${row.pending.join('、')}',
                              style: const TextStyle(fontSize: 10, color: Color(0xFF92400E)),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: importing || importable == 0 ? null : onImport,
              icon: importing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.playlist_add, size: 18),
              label: Text(
                importable == 0
                    ? '没有可直接导入的课次（时间/地点待确认）'
                    : '导入到日历（$importable 门）',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
