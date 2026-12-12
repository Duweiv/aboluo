/// 课表 PDF 解析的 PDF 层——用 pdfrx（PDFium）取出每个文本片段的坐标，
/// 再交给 [parseTimetableFragments] 做列聚类与课程切分。
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_rotation_fix.dart';
import 'timetable_core.dart';

/// 解析教务系统导出的课表 PDF。
///
/// :param bytes: PDF 字节
/// :param periodMap: "单个节次 → (开始, 结束)" 对照表（来自学期设置）；
///                    为空时开始/结束时间为 null 并标记待确认（不猜时间）。
Future<TimetableParse> parseTimetablePdf(
  Uint8List bytes,
  Map<int, (String, String)> periodMap,
) async {
  // 引擎级 API 在任何 widget 之前使用时必须先初始化
  await pdfrxFlutterInitialize();
  // Android 版 PDFium 会丢弃「内容流以 90° 旋转矩阵开头 + 纯中文填充」的文字，
  // 教务系统导出的课表常见这种冗余写法；先剥离再交给引擎
  final document = await PdfDocument.openData(fixRedundantPageRotation(bytes));
  try {
    final pages = <List<PdfFragment>>[];
    for (final page in document.pages) {
      final text = await page.loadStructuredText();
      final fragments = <PdfFragment>[];
      for (final fragment in text.fragments) {
        final value = fragment.text.trim();
        if (value.isEmpty) continue;
        // PDF 页面坐标（y 向上为正）；取片段底边作为基线 y，与 pypdf 的 tm[5] 对应
        fragments.add(
          PdfFragment(
            y: fragment.bounds.bottom,
            x: fragment.bounds.left,
            text: value,
          ),
        );
      }
      pages.add(fragments);
    }
    return parseTimetableFragments(pages, periodMap);
  } finally {
    await document.dispose();
  }
}

/// 用 pdfrx 提取 PDF 全文（常规"提取文本"模式用，非课表）。
Future<String> extractPdfText(Uint8List bytes) async {
  await pdfrxFlutterInitialize();
  final document = await PdfDocument.openData(fixRedundantPageRotation(bytes));
  try {
    final buffer = StringBuffer();
    for (final page in document.pages) {
      final text = await page.loadStructuredText();
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(text.fullText);
    }
    return buffer.toString();
  } finally {
    await document.dispose();
  }
}
