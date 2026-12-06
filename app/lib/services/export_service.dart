import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// ICS 文件的落地与分享。
///
/// 思路：从后端拿到标准 RFC 5545 文本 → 写入应用文档目录 → 交给系统分享面板，
/// 用户可选择"日历"直接导入，也可以发到微信/邮箱。
class ExportService {
  ExportService._();

  /// 文件名形如 `我的日程-20261206.ics`
  static String buildFileName([DateTime? now]) {
    final value = now ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '我的日程-${value.year}${two(value.month)}${two(value.day)}.ics';
  }

  static Future<File> saveToDocuments(Uint8List bytes, {String? fileName}) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${fileName ?? buildFileName()}');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// 打开系统分享面板
  static Future<void> shareFile(File file, {String? text}) async {
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'text/calendar')],
      text: text ?? '由「文本日程提取系统」导出的日程，可直接导入系统日历。',
      subject: '我的日程',
    );
  }

  /// 一步完成：保存 + 分享
  static Future<File> exportAndShare(Uint8List bytes) async {
    final file = await saveToDocuments(bytes);
    await shareFile(file);
    return file;
  }
}