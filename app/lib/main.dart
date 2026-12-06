import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'screens/home_screen.dart';
import 'services/api_client.dart';
import 'services/notification_service.dart';
import 'services/settings_service.dart';
import 'theme/app_theme.dart';

/// 应用入口。
///
/// 启动时做三件事：
///   1. 读取用户保存的后端地址（默认指向安卓模拟器的 10.0.2.2）；
///   2. 初始化本地通知与 timezone 数据；
///   3. 注入统一的 [ApiClient]，供三个页面共享（登录态无关，无需状态管理库）。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final baseUrl = await SettingsService.loadBaseUrl();
  final ownerKey = await SettingsService.loadOwnerKey();
  await NotificationService.instance.init();
  runApp(ScheduleExtractApp(initialBaseUrl: baseUrl, initialOwnerKey: ownerKey));
}

class ScheduleExtractApp extends StatefulWidget {
  const ScheduleExtractApp({
    super.key,
    required this.initialBaseUrl,
    this.initialOwnerKey = '',
  });

  final String initialBaseUrl;

  /// 空间码：多人共用后端时区分数据归属，空表示 default 空间
  final String initialOwnerKey;

  @override
  State<ScheduleExtractApp> createState() => _ScheduleExtractAppState();
}

class _ScheduleExtractAppState extends State<ScheduleExtractApp> {
  late String _baseUrl;
  late final ApiClient _api;

  @override
  void initState() {
    super.initState();
    _baseUrl = widget.initialBaseUrl;
    _api = ApiClient(baseUrl: _baseUrl)..ownerKey = widget.initialOwnerKey;
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  /// 设置页改了地址后，同步更新客户端并触发重建
  void _handleBaseUrlChanged(String value) {
    setState(() => _baseUrl = value);
    _api.baseUrl = value;
  }

  /// 设置页改了空间码后同步到客户端（下一次请求立即生效）
  void _handleOwnerKeyChanged(String value) {
    setState(() {});
    _api.ownerKey = value;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '文本日程提取',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: HomeScreen(
        api: _api,
        baseUrl: _baseUrl,
        onBaseUrlChanged: _handleBaseUrlChanged,
        onOwnerKeyChanged: _handleOwnerKeyChanged,
      ),
    );
  }
}