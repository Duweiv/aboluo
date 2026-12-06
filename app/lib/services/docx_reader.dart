/// docx 文本提取——替代原后端 `documents.py` 的 docx 解析。
///
/// docx 本质是一个 zip：`word/document.xml` 里按 `w:p`（段落）和 `w:tbl`（表格）
/// 组织内容。提取规则与原后端一致：
/// * 段落：拼接段内所有 `w:t` 文本；
/// * 表格：每个单元格内文本拼成一段，同一行的单元格用 ` | ` 连接；
/// * 空段落跳过。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// 从 docx 字节中提取纯文本（按段落/表格行分行）。
String extractDocxText(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final documentFile = archive.findFile('word/document.xml');
  if (documentFile == null) {
    throw const FormatException('这不是有效的 docx 文件（缺少 word/document.xml）');
  }
  final document = XmlDocument.parse(utf8.decode(documentFile.content));

  final bodies = document.rootElement.findElements('body').toList();
  if (bodies.isEmpty) return '';
  final body = bodies.first;

  final lines = <String>[];
  for (final node in body.childElements) {
    switch (node.localName) {
      case 'p':
        final text = _collectText(node).trim();
        if (text.isNotEmpty) lines.add(text);
      case 'tbl':
        for (final row in node.findElements('tr').toList()) {
          final cells = <String>[];
          for (final cell in row.findElements('tc').toList()) {
            final text = _collectText(cell).trim();
            cells.add(text);
          }
          final line = cells.join(' | ').trim();
          if (line.isNotEmpty) lines.add(line);
        }
    }
  }
  return lines.join('\n');
}

/// 收集元素下的全部 `w:t` 文本（保留节点顺序）。
String _collectText(XmlElement element) {
  final buffer = StringBuffer();
  void walk(XmlElement node) {
    for (final child in node.childElements) {
      if (child.localName == 't') {
        buffer.write(child.innerText);
      } else {
        walk(child);
      }
    }
  }

  walk(element);
  return buffer.toString();
}
