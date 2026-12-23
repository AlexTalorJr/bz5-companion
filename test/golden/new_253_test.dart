// v0.2.54+253 — новые сцены: карточка предупреждения о батарее (BZ5 и BZ3)
// и строка «100 вместо 120» под атласом.
//
// Родителю старше этой сборки файл не копируется (golden.yml). Экран
// паспорта здесь не снимается: он читает базу, а сам файл PDF проверяет
// test/battery_253_test.dart.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:bz5_companion/data/atlas_projection.dart';
import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/services/battery_alerts.dart';
import 'package:bz5_companion/services/battery_days.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/speed_profile_service.dart';
import 'package:bz5_companion/widgets/atlas_speed_cost.dart';
import 'package:bz5_companion/widgets/battery_alert_card.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

/// Голова в P: остаток 43 кВт·ч.
class _ParkedHal extends HeadUnitHal {
  @override
  double? get halGear => 1;
  @override
  double? get halRemainingKwh => 43;
}

class _Days extends ChangeNotifier implements BatteryDaysService {
  @override
  List<BatteryAlert> get openAlerts => const [
        (
          kind: BatteryAlertKind.insulation,
          day: '2026-12-23',
          value: 8.2,
          usual: 17.4
        )
      ];
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Speed extends ChangeNotifier implements SpeedProfileService {
  @override
  double? get currentAtlasTempC => 17;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final _t = DateTime(2026, 10, 1);

AtlasSnapshotRow _row(int band, double kwh, int n) => AtlasSnapshotRow(
      id: n,
      clientUuid: 'u$band$n',
      sessionUid: 's$n',
      source: 'hu',
      bandKmh: band,
      tempWindowC: 15,
      kwh100: kwh,
      steadySeconds: 120,
      startedAt: _t.add(Duration(hours: n)),
      frozenAt: _t.add(Duration(hours: n, minutes: 5)),
      updatedAt: _t,
    );

void main() {
  setUpAll(loadGoldenFonts);

  for (final light in goldenThemes) {
    for (final d in [kBz5, kBz3]) {
      testWidgets('battery_alert ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            providers: [
              ChangeNotifierProvider<BatteryDaysService>.value(value: _Days()),
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: _ParkedHal()),
            ],
            body: const BatteryAlertCard());
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile(goldenPath('battery_alert', d, light: light)));
      });

      testWidgets('atlas_speed_cost ${d.name}${themeTag(light)}',
          (tester) async {
        final data = AtlasGridData.fromRows([
          for (var i = 0; i < 3; i++) ...[
            _row(100, 13.9, i),
            _row(120, 20.8, i + 10),
          ]
        ]);
        await pumpGolden(tester,
            device: d,
            light: light,
            providers: [
              ChangeNotifierProvider<HalTelemetryService>.value(
                  value: _ParkedHal()),
              ChangeNotifierProvider<SpeedProfileService>.value(
                  value: _Speed()),
            ],
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AtlasSpeedCostLine(
                  data: data, fontSize: d == kBz5 ? 22 : 19),
            ));
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile(goldenPath('atlas_speed_cost', d, light: light)));
      });
    }
  }
}
