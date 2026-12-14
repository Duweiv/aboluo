import 'package:flutter/material.dart';

/// 课程浅底色（原色以 28% 混入暖白），同时用于月历标记。
const List<Color> courseBlockPalette = [
  Color(0xFFDCE1E7), // 雾蓝
  Color(0xFFECDFDD), // 灰豆沙
  Color(0xFFE0E5DD), // 鼠尾草绿
  Color(0xFFE3E0E7), // 燕麦灰紫
  Color(0xFFEFE6DA), // 暖沙
  Color(0xFFD9E7EA), // 湖蓝
  Color(0xFFDAE8E3), // 松石绿
  Color(0xFFE7E9D6), // 橄榄绿
  Color(0xFFF3EBD0), // 麦穗黄
  Color(0xFFF2E3D2), // 杏橙
  Color(0xFFF1DCD5), // 陶土橙
  Color(0xFFF0DBDD), // 玫瑰粉
  Color(0xFFEBDFE6), // 灰兰紫
  Color(0xFFE0DFEB), // 长春花蓝
  Color(0xFFD8E4DD), // 桉叶绿
  Color(0xFFE9EDDD), // 青柠绿
  Color(0xFFF4E2E1), // 浅珊瑚粉
  Color(0xFFDFE6EB), // 冰川蓝
];

/// 按课名取首选色。
///
/// 用自算哈希而不是 `String.hashCode`：后者不保证跨进程稳定，
/// 重启后颜色会跳变。规范化（去装饰符/空白）后哈希，
/// 「操作系统★」和「操作系统」同色。
Color courseBlockColor(String rawTitle) {
  var hash = 0;
  for (final rune in _colorKey(rawTitle).runes) {
    hash = (hash * 31 + rune) & 0x7FFFFFFF;
  }
  return courseBlockPalette[hash % courseBlockPalette.length];
}

/// 去掉标题里的装饰符（★☆ 等）与空白，只留正文。
String _colorKey(String raw) {
  const decorations = '★☆✦✧✩✪✫✬✭✮✯✰※◆◇●○■□▲△▼▽►▸◄◂▪▫•·＊*';
  var title = raw;
  for (final rune in decorations.runes) {
    title = title.replaceAll(String.fromCharCode(rune), '');
  }
  final normalized = title.replaceAll(RegExp(r'\s+'), '');
  return normalized.isEmpty ? raw : normalized;
}

/// 在整份课程数据上分配颜色，供月历和周课表复用。
Color Function(String) assignCourseColors(Iterable<String> courseTitles) {
  final titles = courseTitles.map(_colorKey).toSet().toList()..sort();
  final available = courseBlockPalette.toSet();
  final colors = <String, Color>{};
  for (final title in titles) {
    final preferred = courseBlockColor(title);
    if (available.remove(preferred) || available.isEmpty) {
      colors[title] = preferred;
      continue;
    }
    // 首选色冲突时，沿色板寻找下一个未用颜色。
    var index = courseBlockPalette.indexOf(preferred);
    do {
      index = (index + 1) % courseBlockPalette.length;
    } while (!available.remove(courseBlockPalette[index]));
    colors[title] = courseBlockPalette[index];
  }
  return (title) => colors[_colorKey(title)] ?? courseBlockColor(title);
}
