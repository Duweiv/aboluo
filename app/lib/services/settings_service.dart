import 'package:shared_preferences/shared_preferences.dart';

/// 用户设置：后端地址、通知开关、默认提前提醒时间。
///
/// 安卓模拟器访问宿主机要用 10.0.2.2；真机则填电脑的局域网 IP，
/// 因此这里把地址做成可配置项，并在设置页提供"测试连接"。
class SettingsService {
  static const String defaultBaseUrl = 'http://10.0.2.2:8000';

  static const String _kBaseUrl = 'settings.base_url';
  static const String _kNotifyEnabled = 'settings.notify_enabled';
  static const String _kDefaultRemind = 'settings.default_remind_minutes';
  static const String _kOwnerKey = 'settings.owner_key';

  /// 空间码：多人共用一个后端时区分数据归属；空表示 default 空间
  static Future<String> loadOwnerKey() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kOwnerKey) ?? '';
  }

  static Future<void> saveOwnerKey(String value) async {
    final prefs = await SharedPreferences.getInstance();
    final cleaned = value.trim();
    if (cleaned.isEmpty) {
      await prefs.remove(_kOwnerKey);
    } else {
      await prefs.setString(_kOwnerKey, cleaned);
    }
  }

  static Future<String> loadBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kBaseUrl) ?? defaultBaseUrl;
  }

  static Future<void> saveBaseUrl(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, value.trim());
  }

  static Future<bool> loadNotifyEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kNotifyEnabled) ?? true;
  }

  static Future<void> saveNotifyEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kNotifyEnabled, value);
  }

  static Future<int> loadDefaultRemind() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kDefaultRemind) ?? 15;
  }

  static Future<void> saveDefaultRemind(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kDefaultRemind, minutes);
  }

  static Future<void> reset() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kBaseUrl);
    await prefs.remove(_kNotifyEnabled);
    await prefs.remove(_kDefaultRemind);
    await prefs.remove(_kOwnerKey);
  }
}