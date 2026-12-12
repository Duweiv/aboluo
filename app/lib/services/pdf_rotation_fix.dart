/// PDF 预处理：修复 Android 版 PDFium 的一个文字提取缺陷。
///
/// 缺陷：当内容流以 90° 旋转矩阵开头（如 `0 1 -1 0 595 0 cm`），
/// 且文字为纯中文、普通填充绘制时，Android 版 PDFium 会把整段文字
/// 丢弃（Windows 版同一版本引擎正常）。教务系统导出的课表常见这种
/// 写法——页面本身已有 /Rotate 90，内容流里又画了一个旋转矩阵。
///
/// 处理：把各内容流开头的该旋转矩阵剥掉（矩阵与 /Rotate 重复，
/// 只影响坐标方向，不影响文字内容；解析端有轴归一化兜底），然后
/// 重压缩并重建经典 xref 表。任何一步不满足条件都原样返回。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 内容流开头（允许先有空白）的 90°/270° 旋转矩阵。
final RegExp _rotationCmAtStart = RegExp(
  r'^\s*0 (?:1|-1) (?:-1|1) 0 [-\d.]+ 0 cm\s*',
);

/// 从内容流开头剥离冗余旋转矩阵。无可剥离内容时原样返回。
Uint8List fixRedundantPageRotation(Uint8List bytes) {
  final String text;
  try {
    text = latin1.decode(bytes);
  } on FormatException {
    return bytes;
  }
  if (!text.contains('FlateDecode')) return bytes;

  // 收集需要替换的片段：(起始, 结束, 新文本)
  final spans = <(int, int, String)>[];
  // (?<!end) 避免 "endstream" 中的 "stream" 被误匹配
  final streamRe = RegExp(r'(?<!end)stream(\r\n|\n)');
  for (final m in streamRe.allMatches(text)) {
    final dataStart = m.end;
    final endIdx = text.indexOf('endstream', dataStart);
    if (endIdx < 0) continue;
    var dataEnd = endIdx;
    while (dataEnd > dataStart && (text[dataEnd - 1] == '\n' || text[dataEnd - 1] == '\r')) {
      dataEnd--;
    }
    // 字典：向前回溯一段查找过滤器和 /Length
    final dictFrom = (m.start - 800).clamp(0, text.length);
    final dict = text.substring(dictFrom, m.start);
    if (!dict.contains('/FlateDecode')) continue;
    // /Length 是间接引用时无法安全改写，跳过
    if (RegExp(r'/Length\s+\d+\s+0\s+R').hasMatch(dict)) continue;
    final lenMatch = RegExp(r'/Length\s+(\d+)').firstMatch(dict);
    if (lenMatch == null) continue;

    final raw = text.substring(dataStart, dataEnd);
    final List<int> inflated;
    try {
      inflated = ZLibCodec().decoder.convert(latin1.encode(raw));
    } on FormatException {
      continue;
    } on Exception {
      continue;
    }
    // latin1 往返保证任意二进制内容无损
    final content = latin1.decode(inflated);
    final cmMatch = _rotationCmAtStart.firstMatch(content);
    if (cmMatch == null) continue;
    final stripped = content.substring(cmMatch.end);

    final newData = ZLibCodec().encoder.convert(latin1.encode(stripped));
    final newStreamText = latin1.decode(newData);
    // 替换流数据
    spans.add((dataStart, dataEnd, newStreamText));
    // 替换 /Length 整数
    final lenAbsStart = dictFrom + lenMatch.start + lenMatch.group(0)!.length - lenMatch.group(1)!.length;
    final lenAbsEnd = dictFrom + lenMatch.end;
    spans.add((lenAbsStart, lenAbsEnd, '${newData.length}'));
  }
  if (spans.isEmpty) return bytes;

  // 应用替换，得到新文件文本
  spans.sort((a, b) => a.$1 - b.$1);
  final buf = StringBuffer();
  var pos = 0;
  for (final (s, e, rep) in spans) {
    if (s < pos) return bytes; // 区间重叠，放弃
    buf.write(text.substring(pos, s));
    buf.write(rep);
    pos = e;
  }
  buf.write(text.substring(pos));
  final newText = buf.toString();

  // 重建经典 xref + trailer
  final rebuilt = _rebuildXref(newText);
  if (rebuilt == null) return bytes;
  return latin1.encode(rebuilt);
}

/// 重建经典 xref 表和 trailer。结构不符合预期时返回 null。
String? _rebuildXref(String text) {
  // 跳过 %PDF-n.n 文件头一行，避免头注释里出现 "xref" 干扰
  final headerEnd = text.indexOf('\n', text.indexOf('%PDF-'));
  final searchFrom = headerEnd < 0 ? 0 : headerEnd + 1;
  // 第一个经典 xref 节
  final xrefRe = RegExp(r'xref\s*\r?\n\d+ \d+\s*\r?\n');
  final xrefMatch = xrefRe.firstMatch(text.substring(searchFrom));
  if (xrefMatch == null) return null;
  final bodyEnd = searchFrom + xrefMatch.start;

  // 最后一个 trailer 字典
  final trailerRe = RegExp(r'trailer\s*');
  String? trailerDict;
  for (final tm in trailerRe.allMatches(text)) {
    final dictStart = text.indexOf('<<', tm.end);
    if (dictStart < 0) continue;
    final dictEnd = text.indexOf('>>', dictStart);
    if (dictEnd < 0) continue;
    trailerDict = text.substring(dictStart, dictEnd + 2);
  }
  if (trailerDict == null) return null;

  // 收集对象偏移
  final objOffsets = <int, int>{};
  final objRe = RegExp(r'(\d+) 0 obj');
  for (final om in objRe.allMatches(text.substring(0, bodyEnd))) {
    final n = int.parse(om.group(1)!);
    objOffsets.putIfAbsent(n, () => om.start);
  }
  final sizeMatch = RegExp(r'/Size\s+(\d+)').firstMatch(trailerDict);
  if (sizeMatch == null) return null;
  final size = int.parse(sizeMatch.group(1)!);
  // 对象数量对不上（可能是增量更新结构），放弃改写
  if (objOffsets.length != size - 1) return null;

  final entries = StringBuffer('xref\n0 $size\n0000000000 65535 f \n');
  for (var n = 1; n < size; n++) {
    final off = objOffsets[n];
    if (off == null) return null;
    entries.write(off.toString().padLeft(10, '0'));
    entries.write(' 00000 n \n');
  }
  final xrefStart = bodyEnd;
  return '${text.substring(0, bodyEnd)}'
      '$entries'
      'trailer\n$trailerDict\n'
      'startxref\n$xrefStart\n%%EOF\n';
}
