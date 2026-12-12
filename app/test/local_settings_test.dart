import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:schedule_extract_app/services/local_settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('默认节次作息（长清校区）', () {
    test('默认表本身合法', () {
      expect(LocalSettingsStore.validatePeriodEntries(defaultPeriodEntries), isEmpty);
    });

    test('覆盖 1-10 节且与作息表一致', () {
      final resolved = <int, (String, String)>{
        for (final e in defaultPeriodEntries)
          if (int.tryParse(e.key) != null) int.parse(e.key): (e.start, e.end),
      };
      expect(resolved.length, 10);
      expect(resolved[1], ('08:20', '09:05'));
      expect(resolved[2], ('09:10', '09:55'));
      expect(resolved[3], ('10:05', '10:50'));
      expect(resolved[4], ('10:55', '11:40'));
      expect(resolved[5], ('14:00', '14:45'));
      expect(resolved[8], ('16:30', '17:15'));
      expect(resolved[9], ('19:00', '19:50'));
      expect(resolved[10], ('20:00', '20:50'));
      // 相邻节次开始时间递增
      for (var n = 2; n <= 10; n++) {
        expect(
          resolved[n]!.$1.compareTo(resolved[n - 1]!.$1),
          1,
          reason: '第 $n 节开始时间应晚于第 ${n - 1} 节',
        );
      }
    });

    test('未配置时 resolvePeriodMap 回落到默认表', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final map = await LocalSettingsStore.resolvePeriodMap();
      expect(map.length, 10);
      expect(map[1], ('08:20', '09:05'));
      expect(map[9], ('19:00', '19:50'));
    });

    test('用户配置逐键覆盖默认（如夏令时只改晚上 19:15 开始）', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await LocalSettingsStore.savePeriodMap([
        const PeriodMapEntry(key: '9', start: '19:15', end: '20:00'),
        const PeriodMapEntry(key: '10', start: '20:05', end: '20:50'),
      ]);
      final map = await LocalSettingsStore.resolvePeriodMap();
      // 用户覆盖的两节
      expect(map[9], ('19:15', '20:00'));
      expect(map[10], ('20:05', '20:50'));
      // 其余节次沿用默认作息
      expect(map[1], ('08:20', '09:05'));
      expect(map[8], ('16:30', '17:15'));
    });

    test('清空对照表后恢复回落默认', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await LocalSettingsStore.savePeriodMap(defaultPeriodEntries);
      await LocalSettingsStore.savePeriodMap(const []);
      expect(await LocalSettingsStore.loadPeriodMap(), isEmpty);
      final map = await LocalSettingsStore.resolvePeriodMap();
      expect(map[1], ('08:20', '09:05'));
    });
  });
}
