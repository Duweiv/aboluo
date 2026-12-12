import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:schedule_extract_app/services/pdf_rotation_fix.dart';

/// 组装一个带经典 xref 表的最小 PDF 字节串。
/// :param objects: 对象体列表（第 i 个 → 对象号 i+1）
Uint8List buildPdf(List<String> objects, String trailerDict) {
  final sb = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(sb.length);
    sb.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefStart = sb.length;
  sb.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    sb.write(o.toString().padLeft(10, '0'));
    sb.write(' 00000 n \n');
  }
  sb.write('trailer\n$trailerDict\nstartxref\n$xrefStart\n%%EOF\n');
  return latin1.encode(sb.toString());
}

/// 把（未压缩的）内容流包装成 FlateDecode 流对象字符串。
String flateStreamObject(String content) {
  final data = latin1.decode(ZLibCodec().encoder.convert(latin1.encode(content)));
  return '<< /Length ${data.length} /Filter /FlateDecode >>\nstream\n$data\nendstream';
}

/// 从 PDF 字节串中取第一个流的解压内容。
String inflateFirstStream(Uint8List pdf) {
  final text = latin1.decode(pdf);
  final m = RegExp(r'(?<!end)stream(\r\n|\n)').firstMatch(text)!;
  final end = text.indexOf('endstream', m.end);
  return latin1.decode(ZLibCodec().decoder.convert(latin1.encode(text.substring(m.end, end))));
}

const trailer = '<< /Size 6 /Root 1 0 R >>';
// 4 个常规对象（内容流对象由各用例补充为第 5 个）
final objects = <String>[
  '<< /Type /Catalog /Pages 2 0 R >>',
  '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
  '<< /Type /Page /Parent 2 0 R /Resources 4 0 R /Contents 5 0 R >>',
  '<< /Type /Font /Subtype /Type0 /BaseFont /STSong-Light >>',
];

void main() {
  test('剥离内容流开头的旋转矩阵并重建 xref', () {
    final content = '0 1 -1 0 595 0 cm\nBT /F1 12 Tf 1 0 0 1 100 700 Tm (hello) Tj ET';
    final obj5 = flateStreamObject(content);
    final pdf = buildPdf([...objects, obj5], trailer);

    final fixed = fixRedundantPageRotation(pdf);
    expect(fixed, isNot(pdf), reason: '应当有改动');

    final inflated = inflateFirstStream(fixed);
    expect(inflated.startsWith('0 1 -1 0'), isFalse);
    expect(inflated, 'BT /F1 12 Tf 1 0 0 1 100 700 Tm (hello) Tj ET');

    // /Length 与实际流长度一致
    final text = latin1.decode(fixed);
    final lm = RegExp(r'/Length (\d+) /Filter /FlateDecode').firstMatch(text)!;
    final sm = RegExp(r'(?<!end)stream(\r\n|\n)').firstMatch(text)!;
    final em = text.indexOf('endstream', sm.end);
    expect(int.parse(lm.group(1)!), em - sm.end - 1);

    // xref 偏移与对象实际位置一致（每条目 20 字节）
    final obj5Offset = text.indexOf('5 0 obj');
    final xr = RegExp('xref\\s*\\r?\\n0 6\\s*\\r?\\n').firstMatch(text)!;
    final entry5 = text.substring(xr.end + 20 * 5, xr.end + 20 * 5 + 10);
    expect(int.parse(entry5), obj5Offset);
    expect(text.contains('startxref'), isTrue);
  });

  test('幂等：对已处理文件再处理无变化', () {
    final content = '0 1 -1 0 595 0 cm\nBT ET';
    final pdf = buildPdf([...objects, flateStreamObject(content)], trailer);
    final once = fixRedundantPageRotation(pdf);
    final twice = fixRedundantPageRotation(once);
    expect(twice, once);
  });

  test('非旋转矩阵开头不动', () {
    final content = '1 0 0 1 0 0 cm\nBT ET';
    final pdf = buildPdf([...objects, flateStreamObject(content)], trailer);
    expect(fixRedundantPageRotation(pdf), pdf);
  });

  test('流中间的旋转矩阵不动（只在流开头剥离）', () {
    final content = 'BT ET\n0 1 -1 0 595 0 cm\n1 0 0 1 5 5 Tm';
    final pdf = buildPdf([...objects, flateStreamObject(content)], trailer);
    expect(fixRedundantPageRotation(pdf), pdf);
  });

  test('/Length 为间接引用时不动', () {
    final content = '0 1 -1 0 595 0 cm\nBT ET';
    final data = latin1.decode(ZLibCodec().encoder.convert(latin1.encode(content)));
    final pdf = buildPdf([
      ...objects,
      '<< /Length 6 0 R /Filter /FlateDecode >>\nstream\n$data\nendstream',
      '20',
    ], '<< /Size 7 /Root 1 0 R >>');
    expect(fixRedundantPageRotation(pdf), pdf);
  });

  test('无 FlateDecode 时不动', () {
    final sb = StringBuffer('%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n');
    sb.write('xref\n0 2\n0000000000 65535 f \n'
        '${sb.length.toString().padLeft(10, '0')} 00000 n \n'
        'trailer\n<< /Size 2 /Root 1 0 R >>\nstartxref\n0\n%%EOF\n');
    final pdf = latin1.encode(sb.toString());
    expect(fixRedundantPageRotation(pdf), pdf);
  });

  test('真实课表文件（若存在）：处理后流不再以旋转矩阵开头', () {
    final f = File(r'D:/googledownload/陈泽(2026-2027-1)课表.pdf');
    if (!f.existsSync()) {
      return; // 环境无此文件时跳过
    }
    final bytes = f.readAsBytesSync();
    final fixed = fixRedundantPageRotation(bytes);
    expect(fixed, isNot(bytes));

    // 三个页面的内容流都应完成剥离
    final text = latin1.decode(fixed);
    var streamCount = 0;
    for (final m in RegExp(r'(?<!end)stream(\r\n|\n)').allMatches(text)) {
      final end = text.indexOf('endstream', m.end);
      if (end < 0) continue;
      final dict = text.substring((m.start - 800).clamp(0, text.length), m.start);
      if (!dict.contains('/FlateDecode')) continue;
      streamCount++;
      final inflated = latin1.decode(
        ZLibCodec().decoder.convert(latin1.encode(text.substring(m.end, end))),
      );
      expect(inflated.startsWith('0 1 -1 0'), isFalse, reason: '流 $streamCount 仍带旋转矩阵');
    }
    expect(streamCount, 3, reason: '应有三个内容流');
  });
}
