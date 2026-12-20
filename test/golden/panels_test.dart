// v0.2.47+246 — golden группы Б: панель поездки и баннер зарядки. Они
// читают сервисы через Provider; данные задаёт подменный ConnectionService
// (support/fakes.dart), HAL — настоящий без событий, то есть путь через
// донгл, как на телефоне. Цвета обоих путей одни и те же.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/energy_split_service.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/widgets/charging_banner.dart';
import 'package:bz5_companion/widgets/driver_panels.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

/// Панель поездки на хосте каждого устройства: телефон — компактная в
/// 200 dp (dashboard.dart), голова — половина ширины (driver_view_wide),
/// BZ3 — полная ширина.
Widget _tripHost(GoldenDevice d) {
  switch (d.name) {
    case 'phone':
      return const SizedBox(
          height: 200, child: TripMetricsPanel(compact: true));
    case 'bz5':
      return const SizedBox(
        height: 300,
        child: Row(children: [
          Expanded(child: TripMetricsPanel()),
          Expanded(child: SizedBox.shrink()),
        ]),
      );
    default:
      return const SizedBox(height: 300, child: TripMetricsPanel());
  }
}

void main() {
  setUpAll(loadGoldenFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // v0.2.50+249: каждая цель — в тёмной теме и (по флагу GOLDEN_LIGHT)
  // в светлой; тёмная — прежние имена файлов, сравнение с родителем.
  for (final light in goldenThemes) {
    for (final d in kDevices) {
      group('${d.name}${themeTag(light)}', () {
        testWidgets('trip_metrics_panel', (tester) async {
          final svc = FakeConnection(
            status: ConnectionStatus.connected,
            currentTripId: 10527,
            tripDistanceKm: 23.4,
            tripEnergyUsedPreciseKwh: 3.86,
            tripAvgConsumptionPreciseKwh100km: 16.5,
            tripDuration: const Duration(minutes: 31, seconds: 12),
            tripPeakSpeedKmh: 112,
            tripCurrentAvgSpeedKmh: 45,
          );
          final split = FakeEnergySplit(const LiveEnergySplit(
              10527, (motion: 0.72, climate: 0.18, other: 0.10)));
          await pumpGolden(tester,
              device: d,
              light: light,
              providers: [
                ChangeNotifierProvider<ConnectionService>.value(value: svc),
                ChangeNotifierProvider<HalTelemetryService>.value(
                    value: HalTelemetryService()),
                ChangeNotifierProvider<CostSettings>.value(
                    value: CostSettings()),
                Provider<EnergySplitService>.value(value: split),
              ],
              body: SizedBox(width: d.dp.width, child: _tripHost(d)));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('trip_metrics_panel', d, light: light)));
        });

        testWidgets('charging_banner', (tester) async {
          final svc = FakeConnection(
            status: ConnectionStatus.connected,
            isCharging: true,
            chargingPowerKw: 7.2,
            socPrecisePct: 54.3,
          );
          await pumpGolden(tester,
              device: d,
              light: light,
              scaffold: false,
              providers: [
                ChangeNotifierProvider<ConnectionService>.value(value: svc),
                ChangeNotifierProvider<HalTelemetryService>.value(
                    value: HalTelemetryService()),
              ],
              body: const Scaffold(
                body: ChargingAwareBody(
                  child: Center(child: Text('экран под баннером')),
                ),
              ));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('charging_banner', d, light: light)));
        });
      });
    }
  }
}
