// v0.2.57+256 — сцены: «О приложении» и «Что нового», телефон до первых
// данных и с адаптером, пустые «Тренды», разброс ячеек после полной зарядки.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/screens/about.dart';
import 'package:bz5_companion/screens/cells.dart';
import 'package:bz5_companion/screens/dashboard.dart';
import 'package:bz5_companion/screens/release_notes.dart';
import 'package:bz5_companion/screens/trends.dart';
import 'package:bz5_companion/screens/wide/dashboard_wide.dart';
import 'package:bz5_companion/services/cell_pair.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

/// База только что поставленного приложения.
class _EmptyDb implements AppDatabase {
  @override
  Future<List<Trip>> getTripsInRange(DateTime from, DateTime to) async => [];
  @override
  Future<List<Snapshot>> getSnapshotsInRange(DateTime a, DateTime b) async =>
      [];
  @override
  Future<List<SohHistoryData>> getSohHistoryInRange(
          DateTime a, DateTime b) async =>
      [];
  @override
  Future<Snapshot?> getLatestSnapshot() async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _Conn extends FakeConnection {
  _Conn({
    super.status,
    super.socPrecisePct,
    super.vehicleSpeedKmh,
    super.instantPowerKw,
    super.powerFlowDirection,
    super.rangeEstimateKm,
    super.packVoltageFromCells,
    super.liveCells,
    super.numerics,
  });
  @override
  final AppDatabase db = _EmptyDb();
  @override
  bool get isPolling => status == ConnectionStatus.connected;
}

class _Phone extends HalTelemetryService {
  @override
  bool get canUseHal => false;
  @override
  bool get platformProbed => true;
}

/// Сразу после полной зарядки 24.12: 128 мВ при 100 %.
class _Full extends CellsHal {
  @override
  CellTriple? get halCellTripleForDisplay =>
      (minMv: 3402.0, maxMv: 3530.0, spreadMv: 128.0);
  @override
  bool get useHalForSoc => true;
  @override
  double? get halSocPct => 100;
}

List<SingleChildWidget> _providers(ConnectionService svc,
        HalTelemetryService hal) =>
    [
      ChangeNotifierProvider<ConnectionService>.value(value: svc),
      ChangeNotifierProvider<HalTelemetryService>.value(value: hal),
      ChangeNotifierProvider<HalTelemetryService?>.value(value: hal),
      ChangeNotifierProvider<LocaleService>.value(value: LocaleService()),
      ChangeNotifierProvider<CostSettings>.value(value: CostSettings()),
      ChangeNotifierProvider<CloudSyncService>.value(
          value: FakeCloudSync(
              isRegistered: false, status: CloudSyncStatus.disconnected)),
    ];

void main() {
  setUpAll(loadGoldenFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> scene(WidgetTester tester, String name, GoldenDevice d,
      bool light, Widget body,
      {ConnectionService? svc, HalTelemetryService? hal, String? shows}) async {
    await pumpGolden(tester,
        device: d,
        light: light,
        scaffold: false,
        providers: _providers(
            svc ?? _Conn(), hal ?? (d == kPhone ? _Phone() : CellsHal())),
        body: body);
    if (shows != null) expect(find.textContaining(shows), findsWidgets);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(goldenPath(name, d, light: light)));
    await tester.pumpWidget(const SizedBox());
  }

  for (final light in goldenThemes) {
    final tag = themeTag(light);
    for (final d in kDevices) {
      testWidgets('about ${d.name}$tag',
          (t) => scene(t, 'about', d, light, const AboutScreen(),
              shows: 'Что нового'));
      testWidgets('release_notes ${d.name}$tag',
          (t) => scene(t, 'release_notes', d, light, const ReleaseNotesScreen(),
              shows: '0.2.57 · 25 декабря 2026'));
      testWidgets('trends_empty ${d.name}$tag',
          (t) => scene(t, 'trends_empty', d, light,
              const Scaffold(body: SafeArea(child: TrendsScreen())),
              shows: 'Нет поездок'));
    }

    for (final d in const [kPhone, kBz3]) {
      testWidgets('cells_full ${d.name}$tag',
          (t) => scene(t, 'cells_full', d, light, const CellsScreen(),
              hal: _Full(), shows: 'почти полная'));
    }
    testWidgets('dashboard_full bz5$tag',
        (t) => scene(t, 'dashboard_full', kBz5, light,
            const DashboardWideScreen(),
            hal: _Full(), shows: 'полный заряд, это обычно'));

    testWidgets('phone_start$tag',
        (t) => scene(t, 'phone_start', kPhone, light, const DashboardScreen(),
            shows: 'двумя путями'));
    testWidgets('phone_drive$tag',
        (t) => scene(t, 'phone_drive', kPhone, light, const DashboardScreen(),
            svc: _Conn(
              status: ConnectionStatus.connected,
              socPrecisePct: 64.8,
              vehicleSpeedKmh: 87,
              instantPowerKw: 34.6,
              powerFlowDirection: 1,
              rangeEstimateKm: 312,
              packVoltageFromCells: 446.2,
              liveCells: const [3301, 3309, 3303, 3308, 3302, 3307],
              numerics: const {'791/0009': 4},
            ),
            shows: '312 км'));
  }
}
