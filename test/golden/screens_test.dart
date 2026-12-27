// v0.2.48+247 — golden группы В: экраны целиком, на которых больше всего
// цветов и все рисовальщики (CustomPainter). Добавлены к целям +246 по
// решению владельца 18.12: в +247 цвета 40 файлов уходят в токены темы,
// и снимок экрана — вторая проверка рядом со сверкой ARGB по диффу.
//
//   * экран водителя: BZ3 — DriverViewTallScreen, голова BZ5 —
//     DriverViewWideScreen (на телефоне этих экранов нет); два состояния:
//     разгон с SOC 65 % и рекуперация с низким зарядом 15 %. Полоса
//     мощности и столбики истории — рисовальщики _PowerBar(s)Painter.
//     Голова — с поездкой, BZ3 — без поездки (см. ниже, v0.2.49+248);
//   * ячейки: поячеечный вид (донгл) и тепловая карта модулей — на BZ3
//     и голове; сводка HAL без донгла (рисовальщик полосы разброса) —
//     на всех трёх устройствах;
//
// v0.2.49+248 — СЦЕНЫ ПОПРАВЛЕНЫ ПО ПЕРВОМУ ПРОГОНУ (Golden 18.12, на
// коде +246 упали 4 сцены из 39; приложение не менялось):
//   * BZ3 с поездкой: панель поездки (TripMetricsPanel) стоит прямо в
//     ListView, а внутри у неё строки в Expanded. Отладочная сборка
//     (тесты) падает на «flex при неограниченной высоте»; в релизе
//     проверка выключена, и на голове BZ3 панель видна целиком (фото
//     владельца 18.12). С +252 исправлено, сцена с поездкой — в
//     new_252_test.dart. Здесь снимок BZ3 — без поездки: карточка мощности,
//     передача, SOC, климат на стоянке, нижняя сетка;
//   * телефон, ячейки донгла и тепловая карта: ячейка сетки 70,8 × 41,2
//     dp, её колонке не хватает 13 px (cells.dart, 40 ячеек) — на
//     телефоне подпись обрезается. Снимки — на BZ3 и голове.
// Оба дефекта раскладки — в патче светлой темы или отдельно, по решению
// владельца; в патчах без визуальных изменений экраны не трогаются.
//   * карточки поездки: итог, метрики, одометр, движение и стоянка.
//
// Данные постоянные, время поездки задано числами: снимок родителя и
// текущего коммита обязан совпасть до пикселя, если цвета не менялись.
// Этот файл CI копирует в рабочую копию родителя (на push — HEAD~1, при
// ручном запуске — любой коммит не старше +246), поэтому здесь только
// то, что есть в обоих: экраны, сервисы и подмены, без AppColors.
@Tags(['golden'])
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/screens/cells.dart';
import 'package:bz5_companion/screens/driver_view_tall.dart';
import 'package:bz5_companion/screens/trip_detail.dart';
import 'package:bz5_companion/screens/wide/driver_view_wide.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/energy_split_service.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';
import 'package:bz5_companion/services/power_history_service.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

/// Передача, температуры, SOH BMS, одометр — то, что экраны водителя
/// читают через readNumeric. Передача 4 — D.
const _numerics = <String, double>{
  '791/0009': 4,
  '790/002F': 22,
  '740/0010': 41,
  '740/0011': 43,
  '790/0029': 96,
  '791/0026': 23446,
};

FakeConnection _driving({required bool regen, required bool trip}) =>
    FakeConnection(
      status: ConnectionStatus.connected,
      currentTripId: trip ? 10527 : null,
      tripDistanceKm: 23.4,
      tripEnergyUsedPreciseKwh: 3.86,
      tripAvgConsumptionPreciseKwh100km: 16.5,
      tripDuration: const Duration(minutes: 31, seconds: 12),
      tripPeakSpeedKmh: 112,
      tripCurrentAvgSpeedKmh: 45,
      vehicleSpeedKmh: regen ? 54 : 87,
      instantPowerKw: regen ? -22.3 : 34.6,
      powerFlowDirection: regen ? -1 : 1,
      parkingPawlEngaged: false,
      socPrecisePct: regen ? 15.2 : 65.4,
      rangeEstimateKm: regen ? 72 : 312,
      packVoltageFromCells: regen ? 421.8 : 446.2,
      hvBusV: regen ? 422 : 447,
      packCurrentA: regen ? -52.9 : 77.5,
      globalMinCellMv: 3301,
      globalMaxCellMv: 3312,
      globalMinCellIndex: 47,
      globalMaxCellIndex: 112,
      tripMinTempC: 19,
      tripMaxTempC: 23,
      sohAhPct: 97.5,
      numerics: _numerics,
    );

/// История мощности: 60 отсчётов разгона и рекуперации вперемешку, без
/// случайных чисел — снимок обязан повторяться.
PowerHistoryService _history() {
  var i = 0;
  return PowerHistoryService(read: () {
    final t = i++;
    return 30 * math.sin(t / 4) + 8 * math.cos(t / 1.7);
  });
}

/// 136 ячеек: 3301…3312 мВ по постоянному узору.
final List<int> _cells =
    List<int>.generate(136, (i) => 3301 + (i * 7) % 12);

/// 10 модулей; у M6 датчиков температуры нет (BZ5 так устроен).
final List<ModuleSnapshot> _modules = List<ModuleSnapshot>.generate(10, (i) {
  final n = i + 1;
  final noTemp = n == 6;
  return ModuleSnapshot(
    index: n,
    cellAmV: 3301 + (i * 3) % 9,
    cellBmV: 3304 + (i * 5) % 8,
    temp1C: noTemp ? null : 18.0 + i * 0.7,
    temp2C: noTemp ? null : 18.5 + i * 0.6,
    temp1Reported: !noTemp,
    temp2Reported: !noTemp,
  );
});

Trip _trip() => Trip(
      id: 10527,
      startedAt: DateTime(2026, 12, 2, 8, 14),
      endedAt: DateTime(2026, 12, 2, 8, 52),
      sampleCount: 2280,
      startSoc: 78,
      endSoc: 71.5,
      minSoc: 71.5,
      maxSoc: 78,
      startOdometer: 23412.3,
      endOdometer: 23446.1,
      distanceKm: 33.8,
      energyUsedKwh: 5.42,
      avgConsumptionKwh100km: 16.0,
      peakSpeedKmh: 112,
      peakPowerKw: 96,
      peakRegenKw: 41,
      regenEnergyKwh: 0.87,
      avgMovingSpeedKmh: 63.4,
      movingSeconds: 1920,
      idleSeconds: 360,
      minBatteryTempC: 19,
      maxBatteryTempC: 23,
      maxCellSpreadMv: 11,
    );

void main() {
  setUpAll(loadGoldenFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // v0.2.50+249: каждая цель — в тёмной теме и (по флагу GOLDEN_LIGHT)
  // в светлой; тёмная — прежние имена файлов, сравнение с родителем.
  for (final light in goldenThemes) {
    // ── экран водителя: BZ3 (высокий) и голова BZ5 (широкий) ──
    for (final d in [kBz3, kBz5]) {
      for (final regen in [false, true]) {
        final target = regen ? 'driver_regen' : 'driver_drive';
        // v0.2.49+248: поездка только на голове (BZ3 — см. шапку файла).
        final trip = d == kBz5;
        testWidgets('$target ${d.name}${themeTag(light)}', (tester) async {
          final hist = _history();
          await pumpGolden(tester,
              device: d,
              light: light,
              scaffold: false,
              providers: [
                ChangeNotifierProvider<ConnectionService>.value(
                    value: _driving(regen: regen, trip: trip)),
                ChangeNotifierProvider<HalTelemetryService>.value(
                    value: HalTelemetryService()),
                ChangeNotifierProvider<LocaleService>.value(
                    value: LocaleService()),
                ChangeNotifierProvider<CostSettings>.value(
                    value: CostSettings()),
                ChangeNotifierProvider<PowerHistoryService>.value(value: hist),
                Provider<EnergySplitService>.value(
                    value: FakeEnergySplit(const LiveEnergySplit(
                        10527, (motion: 0.72, climate: 0.18, other: 0.10)))),
              ],
              body: Scaffold(
                body: d == kBz5
                    ? const DriverViewWideScreen()
                    : const DriverViewTallScreen(),
              ));
          // Таймер истории — раз в секунду: минута поддельного времени
          // наполняет полосу столбиков.
          await tester.pump(const Duration(seconds: 60));
          await tester.pump();
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath(target, d, light: light)));
          hist.dispose();
        });
      }
    }

    for (final d in kDevices) {
      group('${d.name}${themeTag(light)}', () {
        // ── ячейки: поячеечный вид и тепловая карта (донгл) ──
        // v0.2.49+248: не на телефоне — сетка там не помещается (шапка).
        for (final thermal in [if (d != kPhone) ...[false, true]]) {
          final target = thermal ? 'cells_thermal' : 'cells_obd';
          testWidgets(target, (tester) async {
            await pumpGolden(tester,
                device: d,
                light: light,
                scaffold: false,
                providers: [
                  ChangeNotifierProvider<ConnectionService>.value(
                      value: FakeConnection(
                    status: ConnectionStatus.connected,
                    liveCells: _cells,
                    moduleSnapshots: _modules,
                    globalMinCellMv: 3301,
                    globalMaxCellMv: 3312,
                    packCellCount: 136,
                    packModuleCount: 10,
                  )),
                  ChangeNotifierProvider<HalTelemetryService>.value(
                      value: HalTelemetryService()),
                  ChangeNotifierProvider<LocaleService>.value(
                      value: LocaleService()),
                ],
                body: const CellsScreen());
            if (thermal) {
              // Переключатель режима в заголовке: «Термо».
              // Секунда — дольше ряби нажатия (InkSparkle, около 0,6 с):
              // снимок без следа нажатия, одинаковый на обеих сторонах.
              await tester.tap(find.text('Термо'));
              await tester.pump(const Duration(seconds: 1));
              await tester.pump();
            }
            await expectLater(find.byType(MaterialApp),
                matchesGoldenFile(goldenPath(target, d, light: light)));
          });
        }

        // ── ячейки: сводка HAL без донгла ──
        testWidgets('cells_hal', (tester) async {
          await pumpGolden(tester,
              device: d,
              light: light,
              scaffold: false,
              providers: [
                ChangeNotifierProvider<ConnectionService>.value(
                    value: FakeConnection(
                  status: ConnectionStatus.disconnected,
                  packCellCount: 136,
                  packModuleCount: 10,
                  socPrecisePct: 64.8,
                )),
                ChangeNotifierProvider<HalTelemetryService>.value(
                    value: CellsHal()),
                ChangeNotifierProvider<LocaleService>.value(
                    value: LocaleService()),
              ],
              body: const CellsScreen());
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('cells_hal', d, light: light)));
        });

        // ── карточки поездки ──
        testWidgets('trip_cards', (tester) async {
          final trip = _trip();
          await pumpGolden(tester,
              device: d,
              light: light,
              providers: [
                ChangeNotifierProvider<ConnectionService>.value(
                    value: FakeConnection(
                        status: ConnectionStatus.connected)),
                ChangeNotifierProvider<CostSettings>.value(
                    value: CostSettings()),
              ],
              body: SizedBox(
                width: d.dp.width,
                height: d.dp.height,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TripSummaryCard(
                        trip: trip,
                        svc: FakeConnection(status: ConnectionStatus.connected)),
                    const SizedBox(height: 12),
                    DerivedMetricsCard(trip: trip),
                    const SizedBox(height: 12),
                    OdometerRangeCard(trip: trip),
                    const SizedBox(height: 12),
                    MovingIdleDonutCard(trip: trip),
                  ],
                ),
              ));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('trip_cards', d, light: light)));
        });
      });
    }
  }
}
