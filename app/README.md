# 安卓客户端（Flutter）

与 FastAPI 后端共享同一套接口：本地文件选择、日程缓存、系统通知提醒、ICS 导出。

## 1. 环境要求

| 依赖 | 版本 | 说明 |
| --- | --- | --- |
| Flutter | ≥ 3.27（Dart ≥ 3.6） | 用到了 `Color.withValues`、`CardThemeData`、`DropdownButtonFormField.initialValue` |
| JDK | 17 | AGP 8.x / Gradle 9.x 要求 |
| Android SDK | platform 36 + build-tools 36 | `compileSdk = flutter.compileSdkVersion` |

首次运行前可先自检：

```bash
flutter doctor -v
```

## 2. 运行

```bash
cd app
flutter pub get
flutter devices            # 确认已连接模拟器/真机
flutter run                # 调试运行
```

**后端地址是最容易踩的坑**，在 App 的「设置 → 后端地址」里填：

| 运行环境 | 地址 |
| --- | --- |
| Android 模拟器（AVD） | `http://10.0.2.2:8000`（默认值，直接指向宿主机） |
| 真机 + 同一 Wi-Fi | `http://<电脑局域网IP>:8000`，例如 `http://192.168.1.10:8000` |
| 真机 + USB | `adb reverse tcp:8000 tcp:8000` 后填 `http://127.0.0.1:8000` |

后端启动时必须监听 `0.0.0.0`（默认命令已带 `--host 0.0.0.0`），否则真机连不上。
填好后点「保存并测试」，页面会显示后端版本与提取引擎状态。

## 3. 构建 APK

```bash
flutter build apk --debug        # 调试包，产物 build/app/outputs/flutter-apk/app-debug.apk
flutter build apk --release      # 正式包（默认用 debug 签名，见下方说明）
flutter build appbundle          # 上架用 AAB
```

实测结果（Flutter 3.50.2 + JDK 17 + Android SDK 36）：

```
√ Built build\app\outputs\flutter-apk\app-release.apk (55.2MB)
```

`android/app/build.gradle.kts` 里 release 仍使用 debug 签名（Flutter 模板默认行为），
正式发布请自行生成 keystore 并替换 `signingConfig`：

```bash
keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

> 如果 `android/` 目录缺失（例如只复制了 `lib/`），在 `app/` 下执行
> `flutter create --platforms=android --project-name schedule_extract_app .`
> 即可补齐平台工程；本仓库已包含完整的 `android/`，一般无需此步。

> `android/local.properties`（含 `flutter.sdk`、`sdk.dir`）是机器相关文件，已加入 `.gitignore`，
> 首次构建时 Flutter 会依据 `ANDROID_HOME` / Android Studio 配置自动生成；
> 若报 "SDK location not found"，手动写入 `sdk.dir=<你的 Android SDK 路径>` 即可。

> 首次构建要下载 Gradle 发行包（约 240MB）与 AGP 依赖。若公司网络/沙箱导致
> `services.gradle.org` 证书校验失败（`PKIX path building failed`），
> 可手动下载 `gradle-9.5.0-all.zip` 放进
> `~/.gradle/wrapper/dists/gradle-9.5.0-all/<hash>/`，Gradle 会自动复用。

## 4. 功能与实现

| 能力 | 实现 |
| --- | --- |
| 文本提取 | "提取"页粘贴文本 → `POST /api/extract/text` → 预览勾选 → `POST /api/schedules/bulk` |
| 本地文件 | `file_picker`（`withData: true`）读字节 → `POST /api/extract/file`（txt / docx / 可复制 pdf，≤8MB） |
| 日历 | 自绘月历网格（类型色点）+ 选中日期的日程列表，无第三方日历依赖 |
| 编辑 | 底部弹层；保存前调用 `/api/schedules/validate`，与网页端、后端同一套规则 |
| 提醒 | `flutter_local_notifications` + `timezone`，提醒时间 = `start - remind_minutes`；每次增删改后全量重排（`syncAll`） |
| 缓存 | `shared_preferences` 存最近一次同步的日程；断网时展示缓存并提示离线 |
| 导出 | `GET /api/schedules/export.ics` → 落盘到应用文档目录 → `share_plus` 调起系统分享 |
| 课表视图 | 日历页顶部「月历 / 课表」切换；课表 7 列（周一…周日），**行由数据里出现的开始/结束时刻生成**，不对齐固定课表 |
| 密集格子 | 同一格里 ≥3 条只显示「N 门课」，点开弹窗看全部详情；<3 条显示简写课程名（前 6 字） |
| 地点直显 | 每个格子的第二行就是完整教室；折叠格里在数量下方列出该格所有教室（去重），无教室显示「地点待确认」 |
| 批量删除 | AppBar 进入多选 → 勾选 / 全选 / 取消全选 → 确认后 `POST /api/schedules/bulk-delete` |
| 学期锚点 | 设置页「第 1 周的周一」→ `PUT /api/settings`；未设置时任何"第 N 周→日期"都显示【待确认】 |
| 空间码 | 设置页「空间码」填与网页端相同的码 → 每个请求带 `X-Owner-Key`，多人共用后端时只看到自己的日程；留空 = `default` 空间 |

> 课表视图的时间**只来自解析结果**：解析里有钟点就按钟点排，没有就由后端标【待确认】，前端不会把"第 3-4 节"自动换算成 10:00。

## 5. 原生侧配置（已写好，改平台工程时别丢）

`android/app/src/main/AndroidManifest.xml`：

- `INTERNET`、`POST_NOTIFICATIONS`（安卓 13+ 动态授权）、`RECEIVE_BOOT_COMPLETED`、`VIBRATE`
- `ScheduledNotificationReceiver`：到点投递通知
- `ScheduledNotificationBootReceiver`：重启后恢复已排期提醒

`android/app/build.gradle.kts`：

- `isCoreLibraryDesugaringEnabled = true` + `coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")`
  （`flutter_local_notifications` 依赖 `java.time`，低版本安卓必须脱糖）

## 6. 目录

```
app/
├── lib/
│   ├── main.dart                 # 入口：读地址、初始化通知、注入 ApiClient
│   ├── models/
│   │   ├── schedule.dart         # Schedule + 类型枚举 + 载荷清洗
│   │   └── extraction.dart       # 提取结果/校验报告
│   ├── services/
│   │   ├── api_client.dart       # 所有接口调用 + 错误归一化
│   │   ├── cache_service.dart    # 本地缓存
│   │   ├── notification_service.dart
│   │   ├── export_service.dart   # ICS 落盘与分享
│   │   └── settings_service.dart
│   ├── screens/                  # 日历 / 提取 / 设置（+ 首页承载底部导航）
│   ├── widgets/                  # 月历网格、日程卡片、编辑弹层
│   ├── theme/app_theme.dart
│   └── utils/                    # 格式化、常量
├── test/schedule_test.dart       # 9 个单元测试
├── android/                      # 已生成并改好权限/脱糖
└── pubspec.yaml
```

## 7. 质量状态

```bash
flutter analyze   # No issues found!
flutter test      # 9 passed
flutter build apk --release   # √ Built ... app-release.apk (55.2MB)
```

关于 `material.dart`：Flutter 3.50 把 `package:flutter/material.dart` 迁到了
`package:material_ui/material_ui.dart`，因此每个引入 Material 的文件都会报一条
`deprecated_member_use`。为兼容 3.27–3.49，本工程继续使用 `material.dart`，
并在 `analysis_options.yaml` 里忽略这一类弃用告警（附注释说明原因）。

依赖版本说明：`file_picker` 使用 **10.x**。8.x 按 `compileSdk 34` 编译，
而 `flutter_plugin_android_lifecycle` 要求 36，会直接构建失败——这是本项目构建时踩到并修复的坑。

## 8. 已知限制

- **提醒使用非精确闹钟**（`inexactAllowWhileIdle`）：不需要 `SCHEDULE_EXACT_ALARM` 权限，代价是系统可能延迟几分钟投递。要精确到分钟可改用 `AndroidScheduleMode.exactAllowWhileIdle` 并在 manifest 里加 `SCHEDULE_EXACT_ALARM`。
- **时区固定 `Asia/Shanghai`**：与后端 `TZ_NAME` 对齐。跨时区使用需接入 `flutter_timezone` 取设备真实时区。
- **无后台同步**：打开 App 或下拉刷新时才与服务端同步；提醒本身已排进系统，离线也会响。