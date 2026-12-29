import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../models/schedule.dart';

/// 系统通知服务（本地通知，不依赖推送服务器）。
///
/// 提醒策略：
///   - 每条日程的提醒时间 = start_time - remind_minutes；
///   - 时间已过则跳过，避免安装后瞬间弹出一堆历史提醒；
///   - 日程新增/修改/删除后调用 [syncAll] 做一次全量重排，逻辑简单且不会漏。
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  static const String _channelId = 'schedule_reminders';
  static const String _channelName = '日程提醒';
  static const String _channelDesc = '课程、作业与任务的到点提醒';

  static const AndroidNotificationDetails _androidDetails = AndroidNotificationDetails(
    _channelId,
    _channelName,
    channelDescription: _channelDesc,
    importance: Importance.max,
    priority: Priority.high,
    enableVibration: true,
    styleInformation: BigTextStyleInformation(''),
  );

  static const NotificationDetails _details = NotificationDetails(android: _androidDetails);

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  // 连续调课或关闭提醒时，上一轮异步排期不能继续写入旧安排。
  int _revision = 0;

  /// 通知插件只接了 Android / iOS；Windows、Web 等平台降级为无操作。
  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<void> init() async {
    if (!_supported || _initialized) return;
    tzdata.initializeTimeZones();
    try {
      // 后端默认使用 Asia/Shanghai；取不到时退回设备本地时区
      tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    } on Exception {
      // 忽略：保留 tz.local 默认值
    }
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _plugin.initialize(settings);
    _initialized = true;
  }

  /// 安卓 13+ 需要动态申请通知权限
  Future<bool> requestPermission() async {
    if (!_supported) return true;
    await init();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final granted = await android?.requestNotificationsPermission();
    return granted ?? true;
  }

  /// 当前是否已获得通知权限
  Future<bool> hasPermission() async {
    if (!_supported) return false;
    await init();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final granted = await android?.areNotificationsEnabled();
    return granted ?? false;
  }

  /// 立即发一条测试通知
  Future<void> showTest() async {
    if (!_supported) return;
    await init();
    await _plugin.show(
      999999,
      '测试提醒',
      '通知渠道工作正常，日程到点时会像这样提醒你。',
      _details,
    );
  }

  /// 重排全部提醒：先清空，再把未来会触发的提醒逐条排进去
  Future<void> syncAll(List<Schedule> schedules) async {
    if (!_supported) return;
    final revision = ++_revision;
    await init();
    if (revision != _revision) return;
    await _plugin.cancelAll();
    final now = DateTime.now();
    for (final schedule in schedules) {
      if (revision != _revision) return;
      final at = schedule.remindAt;
      if (at == null || !at.isAfter(now)) continue;
      await _schedule(schedule, at);
    }
  }

  /// 单条日程：开启则排提醒，关闭则取消
  Future<void> apply(Schedule schedule) async {
    if (!_supported) return;
    await init();
    await _plugin.cancel(schedule.id);
    final at = schedule.remindAt;
    if (at == null || !at.isAfter(DateTime.now())) return;
    await _schedule(schedule, at);
  }

  Future<void> cancel(int id) async {
    if (!_supported) return;
    await init();
    await _plugin.cancel(id);
  }

  Future<void> cancelAll() => syncAll(const []);

  Future<void> _schedule(Schedule schedule, DateTime at) async {
    final body = StringBuffer();
    body.write(_formatTime(schedule.startTime));
    if (schedule.location != null && schedule.location!.isNotEmpty) {
      body.write(' · ${schedule.location}');
    }
    if (schedule.notes != null && schedule.notes!.isNotEmpty) {
      body.write('\n${schedule.notes}');
    }

    await _plugin.zonedSchedule(
      schedule.id,
      schedule.title,
      body.toString(),
      tz.TZDateTime.from(at, tz.local),
      _details,
      // 使用非精确闹钟：无需申请 SCHEDULE_EXACT_ALARM，兼容性更好
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      // Android 忽略该参数，但插件 API 要求显式给出（iOS 用绝对时间语义）
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: 'schedule:${schedule.id}',
    );
  }

  static String _formatTime(DateTime value) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${value.month}月${value.day}日 ${two(value.hour)}:${two(value.minute)}';
  }
}
