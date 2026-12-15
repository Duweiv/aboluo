import 'package:flutter/material.dart';

/// 课表卡片与月历标记共用的浅色系色板。
const List<Color> courseBlockPalette = [
  Color(0xFFCAD8E9), // 雾蓝
  Color(0xFFEAD3D0), // 灰豆沙
  Color(0xFFD3E0CF), // 鼠尾草绿
  Color(0xFFDFD7E9), // 燕麦灰紫
  Color(0xFFEADAC9), // 暖沙
  Color(0xFFC6E1DE), // 湖绿
  Color(0xFFC9E2D6), // 松石绿
  Color(0xFFDEE2C9), // 橄榄绿
  Color(0xFFECE0CB), // 燕麦
  Color(0xFFF0D9C3), // 杏橙
  Color(0xFFEBD0C1), // 陶土
  Color(0xFFEDD2DA), // 玫瑰粉
  Color(0xFFE5D3E2), // 灰兰紫
  Color(0xFFD2D6EC), // 长春花蓝
  Color(0xFFCCE2CF), // 桉叶绿
  Color(0xFFE2E3D1), // 苔绿
  Color(0xFFF1D4CE), // 浅珊瑚粉
  Color(0xFFD2DCE5), // 冰川蓝
];

/// 让暖沙、燕麦偏琥珀，粉色偏玫瑰，避免浅底色直接压暗发灰。
Color courseAccentColor(Color fill, {required bool ongoing}) {
  final hue = HSLColor.fromColor(fill).hue;
  final amber = hue >= 25 && hue < 50;
  final rose = hue >= 330 || hue < 10;
  return HSLColor.fromAHSL(
    1,
    amber ? 37 : rose ? 345 : hue,
    amber ? 0.74 : rose ? 0.61 : 0.48,
    ongoing ? 0.53 : 0.66,
  ).toColor();
}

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
