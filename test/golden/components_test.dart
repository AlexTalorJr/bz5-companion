// v0.2.47+246 — golden группы А: виджеты, которые строятся из одних
// параметров, без сервисов. Каждый — на трёх устройствах (телефон,
// голова BZ5, BZ3). В +246 снимаются эталоны тёмной темы на текущем
// коде; с +247 CI сравнивает их с картинками родительского коммита.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bz5_companion/data/atlas_projection.dart';
import 'package:bz5_companion/widgets/atlas_grid.dart';
import 'package:bz5_companion/widgets/band_card.dart';
import 'package:bz5_companion/widgets/driver_panels.dart';
import 'package:bz5_companion/widgets/energy_split_bar.dart';

import 'support/golden_harness.dart';

AtlasCellStat _cell(int band, int? window, double mean,
    {double? lo, double? hi, int snapshots = 1, int sessions = 1}) {
  final t = DateTime(2026, 11, 20, 12);
  return AtlasCellStat(
    band: band,
    window: window,
    mean: mean,
    lo: lo ?? mean,
    hi: hi ?? mean,
    snapshots: snapshots,
    sessions: sessions,
    steadySeconds: 240,
    firstFrozenAt: t,
    lastFrozenAt: t,
  );
}

/// Атлас с тремя уровнями отметок (1 / 5 / 15 поездок), вилкой, окном
/// без температуры, призраками фронтира и одной новой ячейкой.
AtlasGridData _atlasData() {
  final cells = <AtlasCellStat>[
    _cell(50, 0, 14.2, sessions: 1),
    _cell(60, 0, 15.1, lo: 14.6, hi: 15.7, snapshots: 3, sessions: 6),
    _cell(60, 5, 13.8, snapshots: 2, sessions: 16),
    _cell(90, 5, 17.9, sessions: 2),
    _cell(110, null, 21.4, sessions: 1),
  ];
  const ghosts = <AtlasGhost>[
    AtlasGhost(50, 5),
    AtlasGhost(90, 0),
    AtlasGhost(110, 5),
  ];
  return AtlasGridData(
    cells: cells,
    byKey: {for (final c in cells) c.key: c},
    bands: const [50, 60, 90, 110],
    windows: const [0, 5, null],
    ghosts: ghosts,
    ghostKeys: {for (final g in ghosts) g.key},
    newKeys: {cells.last.key},
    monthsTouched: const {9, 10, 11},
    firstEver: DateTime.now().subtract(const Duration(days: 30)),
    lastEver: DateTime.now(),
    best: cells[2],
    firstCell: cells.first,
    seasonLoC: 0,
    seasonHiC: 9,
  );
}

AtlasGridScale _scaleOf(GoldenDevice d) => switch (d.name) {
      'bz5' => AtlasGridScale.bz5,
      'bz3' => AtlasGridScale.bz3,
      _ => AtlasGridScale.phone,
    };

void main() {
  setUpAll(loadGoldenFonts);

  // v0.2.50+249: каждая цель — в тёмной теме и (по флагу GOLDEN_LIGHT)
  // в светлой; тёмная — прежние имена файлов, сравнение с родителем.
  for (final light in goldenThemes) {
    for (final d in kDevices) {
      group('${d.name}${themeTag(light)}', () {
        testWidgets('energy_split_bar', (tester) async {
          await pumpGolden(tester,
              device: d,
              light: light,
              body: const Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox(
                  width: 360,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      EnergySplitBar(
                          shares: (motion: 0.72, climate: 0.18, other: 0.10)),
                      SizedBox(height: 12),
                      // v2: «движение» может быть отрицательным — не рисуется.
                      EnergySplitBar(
                          shares: (motion: -0.05, climate: 0.80, other: 0.25),
                          height: 8),
                    ],
                  ),
                ),
              ));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('energy_split_bar', d, light: light)));
        });

        testWidgets('band_card', (tester) async {
          final bz3 = d.name == 'bz3';
          final w = bz3 ? 680.0 : 380.0;
          // v0.2.48+247: Wrap вместо колонки. Три карточки одна под другой
          // не помещались по высоте на голове (656 dp минус отступы) — в
          // +246 тест падал на переполнении колонки на 108 px, ошибка
          // раскладки теста, не приложения. На голове карточки встают в
          // строку, на телефоне и BZ3 — одна под другой, как раньше.
          await pumpGolden(tester,
              device: d,
              light: light,
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: w,
                      child: BandCard(
                          bz3: bz3,
                          model: const BandCardModel(
                              band: 60,
                              timeS: 96,
                              tempWindow: 0,
                              kwh100: 15.3,
                              atlasMean: 15.1,
                              atlasDrives: 6)),
                    ),
                    SizedBox(
                      width: w,
                      child: BandCard(
                          bz3: bz3,
                          model: const BandCardModel(
                              band: 90,
                              timeS: 240,
                              tempWindow: 5,
                              kwh100: 17.6,
                              atlasMean: 17.9,
                              atlasDrives: 2)),
                    ),
                    SizedBox(width: w, child: BandEmptyState(bz3: bz3)),
                  ],
                ),
              ));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('band_card', d, light: light)));
        });

        testWidgets('atlas_grid', (tester) async {
          final data = _atlasData();
          await pumpGolden(tester,
              device: d,
              light: light,
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: d.dp.width - 32,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AtlasGrid(
                        data: data,
                        scale: _scaleOf(d),
                        pending: const [
                          AtlasPending(band: 90, window: 0, kwh100: 18.2),
                        ],
                        intentKey: atlasCellKey(50, 5),
                      ),
                      const SizedBox(height: 12),
                      const AtlasMarkLegend(),
                      const SizedBox(height: 12),
                      AtlasYearRow(data: data),
                      const SizedBox(height: 12),
                      const AtlasGhostCell(size: 48, radius: 8),
                    ],
                  ),
                ),
              ));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('atlas_grid', d, light: light)));
        });

        testWidgets('trip_cell', (tester) async {
          await pumpGolden(tester,
              device: d,
              light: light,
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: 380,
                  height: 90,
                  child: Row(
                    children: [
                      const Expanded(
                          child: TripCell(
                              value: '23.4', unit: 'km', label: 'расстояние')),
                      // v0.2.48+247: было consumptionColor(16.5) —
                      // шкала ждёт AppColors, а стенд их не трогает
                      // (компилируется на родителе). 16.5 kWh/100km
                      // по шкале — fg.white; сама шкала снимается
                      // в trip_metrics_panel.
                      // v0.2.50+249: без valueColor — TripCell сам
                      // берёт fg.white из темы (в тёмной это
                      // прежний Colors.white бит в бит), и светлый
                      // снимок не получает белое на белом.
                      const Expanded(
                          child: TripCell(
                              value: '16.5',
                              unit: 'kWh/100km',
                              label: 'расход')),
                      const Expanded(
                          child: TripCell(
                              value: '—',
                              unit: 'считается…',
                              label: 'расход',
                              isCalculating: true)),
                    ],
                  ),
                ),
              ));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath('trip_cell', d, light: light)));
        });
      });
    }
  }
}
