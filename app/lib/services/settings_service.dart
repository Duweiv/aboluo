import 'package:shared_preferences/shared_preferences.dart';

/// 用户设置：通知开关、默认提前提醒时间。
///
/// 纯离线版不再有后端地址与空间码；学期设置见 [LocalSettingsStore]。
class SettingsService {
  static const String _kNotifyEnabled = 'settings.notify_enabled';
  static const String _kDefaultRemind = 'settings.default_remind_minutes';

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
    await prefs.remove(_kNotifyEnabled);
    await prefs.remove(_kDefaultRemind);
  }
}
