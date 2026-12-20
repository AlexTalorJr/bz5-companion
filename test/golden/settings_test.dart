// v0.2.47+246 — golden экрана настроек. Телефон и BZ3 — без платформы
// HAL (настоящий сервис без событий), голова BZ5 — HAL есть и выбран
// (HeadUnitHal). Облако подключено, донгл не подключён. Скрытый раздел
// «Дополнительно» не показывается (advanced_unlocked нет в настройках).
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/screens/settings.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';
import 'support/theme_compat.dart';

void main() {
  setUpAll(loadGoldenFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // v0.2.50+249: каждая цель — в тёмной теме и (по флагу GOLDEN_LIGHT)
  // в светлой; тёмная — прежние имена файлов, сравнение с родителем.
  for (final light in goldenThemes) {
    for (final d in kDevices) {
      testWidgets('settings_screen ${d.name}${themeTag(light)}', (tester) async {
        final svc = FakeConnection(status: ConnectionStatus.disconnected);
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: [
              ChangeNotifierProvider<ConnectionService>.value(value: svc),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value:
                      d.name == 'bz5' ? HeadUnitHal() : HalTelemetryService()),
              ChangeNotifierProvider<CostSettings>.value(value: CostSettings()),
              ChangeNotifierProvider<LocaleService>.value(
                  value: LocaleService()),
              ChangeNotifierProvider<CloudSyncService>.value(
                  value: FakeCloudSync()),
              // v0.2.50+249: строка «Внешний вид» читает ThemeService (на
              // родителе до +249 список пуст — support/theme_compat).
              ...themeProviders(),
            ],
            body: const SettingsScreen());
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile(goldenPath('settings_screen', d, light: light)));
      });
    }
  }
}
