// v0.2.53+252 — новые сцены: дашборд BZ5 с запасом и остатком в кВт·ч,
// водитель BZ3 с поездкой, «Статус» с названиями неисправностей, журнал
// зарядок.
//
// ФАЙЛ `new_<сборка>_test.dart` НЕ ИДЁТ НА РОДИТЕЛЯ СТАРШЕ ЭТОЙ СБОРКИ
// (.github/workflows/golden.yml): там нет журнала зарядок, а панель
// поездки BZ3 в списке падает. Эталоны первого прогона берутся с текущего
// кода — цели перечислены в expected_changes.txt. Со следующего патча
// сцены сравниваются с родителем, как все.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/screens/charges.dart';
import 'package:bz5_companion/screens/driver_view_tall.dart';
import 'package:bz5_companion/screens/status.dart';
import 'package:bz5_companion/screens/wide/dashboard_wide.dart';
import 'package:bz5_companion/services/car_status_service.dart';
import 'package:bz5_companion/services/charge_journal.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/energy_split_service.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';
import 'package:bz5_companion/services/power_history_service.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

/// Голова на стоянке: 77 %, запас 300 км, остаток 49,2 кВт·ч.
class _ParkedHal extends HeadUnitHal {
  @override
  bool get useHalForSoc => true;
  @override
  double? get halSocPct => 77.4;
  @override
  double? get halSocDisplayPct => 77;
  @override
  bool get useHalForRange => true;
  @override
  double? get halRangeKm => 300;
  @override
  ({double? kwh, bool expected}) get halRemainingShown =>
      (kwh: 49.2, expected: true);
  @override
  bool get useHalForGear => true;
  @override
  double? get halGear => 1;
  @override
  bool get useHalForPackV => true;
  @override
  double? get halPackVoltage => 451.6;
  @override
  bool get useHalForOdometer => true;
  @override
  double? get halOdometerKm => 13813;
}

class _Journal extends ChangeNotifier implements ChargeJournal {
  _Journal(this.charges);
  @override
  final List<Charge> charges;
  @override
  bool get isLoaded => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Charge _charge(int id, DateTime a, DateTime b,
        {bool exact = false,
        double s0 = 50.8,
        double s1 = 98.9,
        double kwh = 33.9,
        String source = 'bms',
        String kind = 'ac',
        double? peak,
        double? billed,
        double? price,
        String? place}) =>
    Charge(
      id: id,
      clientUuid: 'c$id',
      startedAt: a,
      endedAt: b,
      timesExact: exact,
      socStart: s0,
      socEnd: s1,
      energyKwh: kwh,
      energySource: source,
      kind: kind,
      peakKw: peak,
      billedKwh: billed,
      pricePerKwh: price,
      currency: price == null ? null : 'Br',
      place: place,
      dismissed: false,
      measuredDirty: false,
      ownerDirty: '',
      onServer: true,
    );

final _charges = [
  _charge(4, DateTime(2026, 12, 20, 22, 9), DateTime(2026, 12, 21, 11, 2),
      billed: 37.2),
  _charge(3, DateTime(2026, 12, 17, 19, 6), DateTime(2026, 12, 17, 19, 33),
      exact: true,
      s0: 13.7,
      s1: 66,
      kwh: 35.9,
      kind: 'dc',
      peak: 88.7,
      price: 0.89,
      place: 'Быстрая станция'),
  _charge(2, DateTime(2026, 11, 27, 18, 32), DateTime(2026, 11, 28, 15, 9),
      s0: 29.3, kwh: 49.1, kind: 'unknown'),
  _charge(1, DateTime(2026, 11, 20, 21, 20), DateTime(2026, 11, 21, 11, 55),
      s0: 40.5, kwh: 38.1, source: 'soc', kind: 'unknown'),
];

/// Ответы машины: PCS (18), выход из полосы (20) и сообщение о холодной
/// батарее (6).
void _mockCar(WidgetTester tester, String platform) {
  CarStatusService.forgetPlatform();
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('bz5_companion/native_car'), (call) async {
    return switch (call.method) {
      'queryCarStatus' => {
          'available': true,
          'kv': {
            'car_status_issue_num': '3',
            'car_status_issue':
                '[{"mIssueId":18,"mIssueColor":2,"mIssueTime":1766400000000},'
                    '{"mIssueId":20,"mIssueColor":2,"mIssueTime":1766400000000},'
                    '{"mIssueId":6,"mIssueColor":2,"mIssueTime":1766400000000}]',
            'car_status_maintenance_mile': '20001',
          },
        },
      'halActivePlatform' => {
          'platformId': platform,
          'displayName': platform == 'BZ5' ? 'Toyota bZ5' : 'Toyota bZ3',
          'engineKind': platform == 'BZ5' ? 'FIELDS' : 'GETTERS',
        },
      _ => null,
    };
  });
}

void main() {
  setUpAll(() async {
    await loadGoldenFonts();
    await initializeDateFormatting('ru');
  });
  setUp(() => SharedPreferences.setMockInitialValues(
      {'cost_per_kwh': 0.32, 'currency_symbol': 'Br'}));

  for (final light in goldenThemes) {
    testWidgets('dashboard_wide bz5${themeTag(light)}', (tester) async {
      _mockCar(tester, 'BZ5');
      await pumpGolden(tester,
          device: kBz5,
          light: light,
          scaffold: false,
          providers: [
            ChangeNotifierProvider<ConnectionService>.value(
                value: FakeConnection()),
            ChangeNotifierProvider<HalTelemetryService>.value(
                value: _ParkedHal()),
            ChangeNotifierProvider<LocaleService>.value(
                value: LocaleService()),
          ],
          body: const DashboardWideScreen());
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile(goldenPath('dashboard_wide', kBz5, light: light)));
    });

    testWidgets('driver_trip bz3${themeTag(light)}', (tester) async {
      _mockCar(tester, 'BZ3');
      final hist = PowerHistoryService(read: () => 21.5);
      await pumpGolden(tester,
          device: kBz3,
          light: light,
          scaffold: false,
          providers: [
            ChangeNotifierProvider<ConnectionService>.value(
                value: FakeConnection(
              status: ConnectionStatus.connected,
              currentTripId: 1041,
              tripDistanceKm: 23.4,
              tripEnergyUsedPreciseKwh: 3.86,
              tripAvgConsumptionPreciseKwh100km: 16.5,
              tripDuration: const Duration(minutes: 31, seconds: 12),
              tripPeakSpeedKmh: 112,
              tripCurrentAvgSpeedKmh: 45,
              vehicleSpeedKmh: 54,
              instantPowerKw: 21.5,
              powerFlowDirection: 1,
              socPrecisePct: 65.4,
              rangeEstimateKm: 260,
            )),
            ChangeNotifierProvider<HalTelemetryService>.value(
                value: HalTelemetryService()),
            ChangeNotifierProvider<LocaleService>.value(
                value: LocaleService()),
            ChangeNotifierProvider<CostSettings>.value(value: CostSettings()),
            ChangeNotifierProvider<PowerHistoryService>.value(value: hist),
            Provider<EnergySplitService>.value(value: FakeEnergySplit(null)),
          ],
          body: const Scaffold(body: DriverViewTallScreen()));
      await tester.pump(const Duration(seconds: 1));
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile(goldenPath('driver_trip', kBz3, light: light)));
      hist.dispose();
    });

    for (final d in [kBz5, kBz3]) {
      testWidgets('status_faults ${d.name}${themeTag(light)}', (tester) async {
        _mockCar(tester, d == kBz5 ? 'BZ5' : 'BZ3');
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: [
              ChangeNotifierProvider<ConnectionService>.value(
                  value: FakeConnection()),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: _ParkedHal()),
              ChangeNotifierProvider<LocaleService>.value(
                  value: LocaleService()),
            ],
            body: const StatusScreen());
        // Только карточки: внизу экрана время чтения до секунды, в снимке
        // оно менялось бы каждый прогон. Элемент списка — своя граница
        // отрисовки, поэтому снимок берётся по нему.
        final body = d == kBz5 ? '_WideBody' : '_NarrowBody';
        await expectLater(
            find.byWidgetPredicate((w) => '${w.runtimeType}' == body),
            matchesGoldenFile(goldenPath('status_faults', d, light: light)));
      });
    }

    for (final d in kDevices) {
      testWidgets('charges_list ${d.name}${themeTag(light)}', (tester) async {
        final cost = CostSettings();
        await cost.load();
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: [
              ChangeNotifierProvider<ChargeJournal>.value(
                  value: _Journal(_charges)),
              ChangeNotifierProvider<CostSettings>.value(value: cost),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: HalTelemetryService()),
              ChangeNotifierProvider<LocaleService>.value(
                  value: LocaleService()),
            ],
            body: const ChargesScreen());
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile(goldenPath('charges_list', d, light: light)));
      });
    }
  }
}
