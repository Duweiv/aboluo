# 阿波罗 · Flutter 安卓客户端

客户端可独立离线运行。课表 PDF 在手机上解析，课程和个人日程保存在应用私有目录中的 SQLite 数据库。学期起点、节次时间和提醒偏好仍由 SharedPreferences 保存。网页端与手机客户端分别管理数据。

## 运行与验证

使用符合 `pubspec.yaml` 要求的 Flutter SDK，并通过 Android Studio 配置 Android SDK。进入仓库的 `app` 目录后执行以下命令。

```bash
flutter doctor -v
flutter pub get
flutter analyze
flutter test
flutter devices
flutter run
```

单元测试和组件测试通过 `sqflite_common_ffi` 使用内存数据库。重启和迁移回滚测试使用独立临时文件。测试不读取手机上的应用数据。

## 调整一次课程

1. 在「设置」中核对开学日期和节次时间。第 1 周从周一开始。也可以在首次导入课表 PDF 时设置开学日期。
2. 在「课表」或「月历」中点按一节课，选择「调整本次课程」。需要修改每周安排时，选择「编辑整门课」。
3. 调课可以跨周、改星期、改起止节次或只换教室。教室留空会沿用整门课的地点。停课只取消所选课次，补课额外增加一节。
4. 在确认前核对新旧安排。与其他课程或个人日程时间重叠时会列出冲突项，仍可继续保存。首尾相接的两个时间段可以正常安排。
5. 在右上角「更多操作 → 课程调整记录」中点按记录，可修改或撤销，包括已从课表中消失的停课。停课后还可「另加一次补课」。

周课表、月历、系统提醒和 ICS 导出共用调整后的课次。右上角斜箭头用于分享，在有个人日程和课程时可以单独分享课表。ICS 是日历快照，不能恢复原始周次规则与调整记录。

## 存储与迁移

- `lib/services/app_database.dart` 首次创建 `aboluo.db` 时，在同一事务中导入旧版 `store.courses` 和 `store.schedules`。保留原 ID、后续自增序号和旧偏好原文。失败会回滚，修复后可重试。成功后只更新 SQLite，旧版不会读取之后的变更。
- `courses` 保存每门课的周次、星期、节次等基础信息。`schedules` 保存带实际日期和时刻的个人日程。早期按周拆开的课表日程在配置学期起点后执行一次合并。
- `course_exceptions` 通过课程 ID 和原周次定位课次。每个原课次最多有一条调课或停课记录，允许多个独立补课。编辑整门课时若要移除有调整的周次，需先撤销相应记录。删除整门课会连同它的调整一起删除。
- `lib/services/course_expansion.dart` 提供实际课次展开、提醒编号和时间冲突判断。新入口应先校验 `CourseException` 并展示冲突，再由 `CourseStore.saveException` 保存，最后刷新页面和提醒。

## 构建和限制

```bash
flutter build apk --debug
flutter build apk --release --split-per-abi
```

APK 位于 `build/app/outputs/flutter-apk/`。当前 release 构建沿用调试签名，仅供试用。覆盖安装时需要使用相同包名和签名。卸载或清除应用数据会移除本机数据库和旧偏好。

- 通知按 Asia/Shanghai 时区排期，使用系统非精确闹钟，实际送达时间可能受系统调度影响。课程提醒覆盖启动或刷新后未来 200 天的课次。
- 课程调整需手动确认。文本提取使用本地规则，目前不会从群聊通知或截图直接生成调课方案。
- 两人协作时，每项功能从最新 `main` 新建独立分支。提交并推送自己的分支后，发起 Pull Request，请同伴检查改动和测试结果，再合并到 `main`。
