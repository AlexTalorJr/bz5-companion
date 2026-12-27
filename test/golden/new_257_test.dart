// v0.2.58+257 — сцены: быстрая зарядка с холодной батареей (экран и строка
// над экраном), окно тарифов, запись быстрой зарядки.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/screens/charges.dart';
import 'package:bz5_companion/screens/wide/charging_view_wide.dart';
import 'package:bz5_companion/services/charge_journal.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';
import 'package:bz5_companion/widgets/charging_banner.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

class _Conn extends FakeConnection {
  _Conn() : super(status: ConnectionStatus.connected);
  @override
  bool get chargingSessionFromStart => false;
  @override
  bool get chargingSessionSawDongle => false;
  @override
  bool get isBleConnected => false;
}

/// Быстрая зарядка 20.11: 34 %, батарея 7 °C, 46 кВт.
class _ColdDc extends HeadUnitHal {
  @override
  bool get halChargingActive => true;
  @override
  String? get halChargerTypeLabel => 'DC';
  @override
  double? get halChargePowerKw => 45.9;
  @override
  bool get useHalForSoc => true;
  @override
  double? get halSocPct => 34.3;
  @override
  double? get halSocDisplayPct => 34;
  @override
  double? get halBatteryTempC => 7;
  @override
  double? get halGear => 1;
}

class _Journal extends ChangeNotifier implements ChargeJournal {
  @override
  final List<Charge> charges = [
    Charge(
      id: 1,
      clientUuid: 'c1',
      startedAt: DateTime(2026, 12, 2, 18, 45),
      endedAt: DateTime(2026, 12, 2, 19, 12),
      timesExact: false,
      socStart: 17.9,
      socEnd: 59.2,
      energyKwh: 26.96,
      energySource: 'soc',
      kind: 'dc',
      dismissed: false,
      measuredDirty: false,
      ownerDirty: '',
      onServer: true,
    )
  ];
  @override
  bool get isLoaded => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUpAll(loadGoldenFonts);
  // Настройки владельца: домашняя цена и тариф для быстрых.
  setUp(() => SharedPreferences.setMockInitialValues({
        'cost_per_kwh': 0.32,
        'currency_symbol': 'Br',
        'tariffs': '[["Быстрая станция",0.73],["Ночь",0.21]]',
      }));

  for (final light in goldenThemes) {
    for (final d in kDevices) {
      Future<void> shot(WidgetTester tester, String name) async {
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile(goldenPath(name, d, light: light)));
        await tester.pumpWidget(const SizedBox());
      }

      testWidgets('charge_fast ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: [
              ChangeNotifierProvider<ConnectionService>.value(
                  value: _Conn()),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: _ColdDc()),
              ChangeNotifierProvider<LocaleService>.value(
                  value: LocaleService()),
            ],
            body: const Scaffold(body: SafeArea(child: ChargingViewWide())));
        expect(find.textContaining('ДО 80%'), findsWidgets);
        expect(find.textContaining('батарея холодная, 7°C'), findsWidgets);
        await shot(tester, 'charge_fast');
      });

      testWidgets('fast_banner ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: [
              ChangeNotifierProvider<ConnectionService>.value(
                  value: _Conn()),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: _ColdDc()),
            ],
            body: const Scaffold(
                body: ChargingAwareBody(
                    child: Center(child: Text('экран под баннером')))));
        expect(find.textContaining('до 80 %'), findsWidgets);
        await shot(tester, 'fast_banner');
      });

      Future<void> money(WidgetTester tester, Widget body) async {
        final cost = CostSettings();
        await cost.load();
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: [
              ChangeNotifierProvider<ChargeJournal>.value(value: _Journal()),
              ChangeNotifierProvider<CostSettings>.value(value: cost),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: HalTelemetryService()),
              ChangeNotifierProvider<LocaleService>.value(
                  value: LocaleService()),
            ],
            body: body);
      }

      testWidgets('tariffs ${d.name}${themeTag(light)}', (tester) async {
        await money(
            tester,
            Scaffold(
                body: Consumer<CostSettings>(
                    builder: (_, c, __) => TariffsDialog(settings: c))));
        expect(find.textContaining('молнией'), findsWidgets);
        await shot(tester, 'tariffs');
      });

      testWidgets('charge_edit ${d.name}${themeTag(light)}', (tester) async {
        await money(tester, const ChargesScreen());
        // 26,96 кВт·ч по тарифу для быстрых, не по домашней цене.
        expect(find.textContaining('19.68 Br'), findsWidgets);
        await tester.tap(find.textContaining('+27.0'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.textContaining('тариф «Быстрая станция»'), findsWidgets);
        await shot(tester, 'charge_edit');
      });
    }
  }
}
