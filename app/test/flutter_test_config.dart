import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// 同一隔离区内使用 SQLite，组件测试的模拟时钟也能正确等待数据库操作。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  await testMain();
}
