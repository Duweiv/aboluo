import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/extraction.dart';
import '../services/api_client.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// 提取页：粘贴文本或选择本地文件 → 预览候选项 → 勾选入库。
class ExtractScreen extends StatefulWidget {
  const ExtractScreen({
    super.key,
    required this.api,
    required this.onSaved,
    this.llmEnabled = false,
  });

  final ApiClient api;

  /// 入库成功后通知外层刷新日历
  final Future<void> Function() onSaved;
  final bool llmEnabled;

  @override
  State<ExtractScreen> createState() => _ExtractScreenState();
}

enum _InputMode { text, file }

class _ExtractScreenState extends State<ExtractScreen> {
  final TextEditingController _textController = TextEditingController();

  _InputMode _mode = _InputMode.text;
  DateTime _baseDate = DateTime.now();
  PlatformFile? _pickedFile;
  ExtractionResult? _result;
  final Set<int> _selected = {};
  bool _busy = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  bool get _canExtract {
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
        setState(() => _error = '文件超过 8MB，请拆分后再上传');
        return;
      }
      setState(() {
        _pickedFile = file;
        _error = null;
      });
    } on Exception catch (error) {
      setState(() => _error = '选择文件失败：$error');
    }
  }

  Future<Uint8List?> _fileBytes(PlatformFile file) async {
    if (file.bytes != null) return file.bytes;
    if (file.path == null) return null;
    return File(file.path!).readAsBytes();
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

  Future<void> _run({required bool save}) async {
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _selected.clear();
    });

    try {
      final ExtractionResult result;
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
        result = await widget.api.extractFile(
          bytes: bytes,
          filename: file.name,
          save: save,
          defaultDate: Formatters.isoDate(_baseDate),
        );
      } else {
        result = await widget.api.extractText(
          text: _textController.text,
          save: save,
          defaultDate: Formatters.isoDate(_baseDate),
        );
      }

      if (!mounted) return;
      if (save) {
        final count = result.saved.length;
        _snack('已提取并保存 $count 条日程');
        await widget.onSaved();
        setState(() {
          _result = null;
          _busy = false;
        });
        return;
      }

      setState(() {
        _result = result;
        _selected.addAll(List.generate(result.items.length, (index) => index));
        _busy = false;
        if (result.items.isEmpty) {
          _error = '没有识别到日程，请确认文本中包含日期或时间信息';
        }
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _busy = false;
      });
    }
  }

  Future<void> _saveSelected() async {
    final result = _result;
    if (result == null || _selected.isEmpty) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final payloads = _selected
          .map((index) => result.items[index].toPayload())
          .toList();
      final created = await widget.api.bulkCreate(payloads);
      if (!mounted) return;
      _snack('已保存 ${created.length} 条日程');
      setState(() {
        _result = null;
        _selected.clear();
        _saving = false;
      });
      await widget.onSaved();
    } on ApiException catch (error) {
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
                    _EngineBadge(llmEnabled: widget.llmEnabled),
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
                else
                  _FilePickerBox(
                    file: _pickedFile,
                    onPick: _pickFile,
                    onClear: () => setState(() => _pickedFile = null),
                  ),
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
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _canExtract ? () => _run(save: false) : null,
                        icon: _busy
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.auto_awesome, size: 18),
                        label: const Text('提取预览'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _canExtract ? () => _run(save: true) : null,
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
        const SizedBox(height: 16),
        const Text(
          '说明：提取结果会先预览，勾选后才写入日历；'
          '未配置大模型时后端会使用本地规则引擎（正则 + 节次表），结果可能需要人工微调。',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.6),
        ),
      ],
    );
  }
}

class _EngineBadge extends StatelessWidget {
  const _EngineBadge({required this.llmEnabled});

  final bool llmEnabled;

  @override
  Widget build(BuildContext context) {
    final color = llmEnabled ? AppTheme.primary : AppTheme.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        llmEnabled ? 'AI 模式' : '规则模式',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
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
              '支持 .txt / .docx / 可复制的 .pdf（≤ 8MB）',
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
            if (result.rejected.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '已跳过 ${result.rejected.length} 条：'
                  '${result.rejected.map((e) => e.reason).toSet().join('、')}',
                  style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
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