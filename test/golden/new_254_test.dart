// v0.2.55+254 — сцены для экранов, которых в Golden не было: паспорт
// батареи со ссылками, аккаунт и привязка, история с панелью поездки,
// подробности поездки, зарядка, тренды, «Данные», атлас целиком, замеры,
// диагностика, карточка предупреждения над дашбордом. Значения взяты
// длинными: пятизначный пробег, трёхзначный расход, 48 часов.
//
// Родителю старше этой сборки файл не копируется (golden.yml). Время
// считается от начала сегодняшнего дня: тренды смотрят на последние 30
// дней, а оба прогона идут в одном запуске CI.
@Tags(['golden'])
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/battery_code.dart';
import 'package:bz5_companion/data/battery_day_codec.dart';
import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/data/passport_rows.dart';
import 'package:bz5_companion/screens/account.dart';
import 'package:bz5_companion/screens/app_diag.dart';
import 'package:bz5_companion/screens/atlas.dart';
import 'package:bz5_companion/screens/battery_passport.dart';
import 'package:bz5_companion/screens/data_management.dart';
import 'package:bz5_companion/screens/diagnostics.dart';
import 'package:bz5_companion/screens/history.dart';
import 'package:bz5_companion/screens/speed_profile.dart';
import 'package:bz5_companion/screens/trends.dart';
import 'package:bz5_companion/screens/trip_detail.dart';
import 'package:bz5_companion/screens/wide/atlas_wide.dart';
import 'package:bz5_companion/screens/wide/charging_view_wide.dart';
import 'package:bz5_companion/screens/wide/dashboard_wide.dart';
import 'package:bz5_companion/screens/wide/history_wide.dart';
import 'package:bz5_companion/services/account_auth_service.dart';
import 'package:bz5_companion/services/battery_alerts.dart';
import 'package:bz5_companion/services/battery_code_service.dart';
import 'package:bz5_companion/services/battery_days.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/db_maintenance.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';
import 'package:bz5_companion/services/passport_links.dart';
import 'package:bz5_companion/services/speed_profile_service.dart';
import 'package:bz5_companion/widgets/battery_alert_card.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

final DateTime _today = () {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}();

Trip _trip(int id, {double km = 1033.8, bool long = false}) {
  final start =
      _today.subtract(Duration(days: id)).add(const Duration(hours: 8));
  final kwh = km * 0.187;
  return Trip(
    id: id,
    clientUuid: 't$id',
    startedAt: start,
    endedAt: start.add(Duration(minutes: long ? 2885 : 58)),
    sampleCount: 22800,
    startSoc: 98.5,
    endSoc: 21.5,
    minSoc: 21.5,
    maxSoc: 98.5,
    startOdometer: 123412.3 - id * 100,
    endOdometer: 123412.3 - id * 100 + km,
    distanceKm: km,
    energyUsedKwh: kwh,
    avgConsumptionKwh100km: 18.7,
    peakSpeedKmh: 162,
    peakPowerKw: 196,
    peakRegenKw: 141,
    regenEnergyKwh: 120.87,
    avgMovingSpeedKmh: 103.4,
    movingSeconds: long ? 100000 : 3000,
    idleSeconds: long ? 73000 : 480,
    minBatteryTempC: -19,
    maxBatteryTempC: 43,
    maxCellSpreadMv: 128,
    source: 'hal',
  );
}

final List<Trip> _trips = [
  _trip(1, long: true),
  for (var i = 2; i < 24; i++) _trip(i, km: 12.4 + (i * 37) % 210),
];

Snapshot _snap(int i) => Snapshot(
      id: i,
      clientUuid: 's$i',
      capturedAt: _today
          .subtract(const Duration(days: 28))
          .add(Duration(hours: 9 + i * 5)),
      soc: 90 - (i * 7) % 70,
      soh: i < 60 ? 97 : 96,
      batteryTempC: -5.0 + (i * 3) % 30,
      cellSpread: 5.0 + (i * 5) % 9,
      odometer: 120000.0 + i * 26,
      // Поездки в сцене короткие, снимков мало: по три на поездку.
      tripId: i < 69 ? 1 + i ~/ 3 : null,
    );

final List<Snapshot> _snaps = [for (var i = 0; i < 125; i++) _snap(i)];

final List<SohHistoryData> _soh = [
  for (final (i, v) in const [(0, 98.7), (1, 97.9), (2, 98.4)])
    SohHistoryData(
      id: i,
      clientUuid: 'h$i',
      sohAhPct: v,
      computedAt: _today.subtract(Duration(days: 25 - i * 10)),
      deltaSocCovered: 41.2,
      source: 'hal',
    ),
];

final List<BatteryDay> _days = [
  for (var i = 0; i < 9; i++)
    BatteryDay(
      id: i,
      day: _today
          .subtract(Duration(days: 9 - i))
          .toIso8601String()
          .substring(0, 10),
      calcVersion: 1,
      samples: 700,
      restSamples: 300,
      restSpreadMv: 6,
      restSpreadMidMv: 6,
      restSpreadBySoc:
          encodeBySoc([for (var b = 0; b < 10; b++) (60, 5.0 + b)]),
      batteryTempC: 4,
      lowestCells: '{"85":60,"133":40}',
      highestCells: '{"31":100}',
      cellMinV: 2.771,
      cellMaxV: 3.514,
      insulationMohm: 17.4,
      insulationMinMohm: 6.1,
      insulationSamples: 500,
      odometerKm: 123412,
      dirty: false,
      rejected: false,
    ),
];

/// Кривая поездки: 120 точек.
List<HalSample> _curve(int trip, String name) {
  final t = _trips.firstWhere((x) => x.id == trip);
  final step = t.endedAt!.difference(t.startedAt) ~/ 120;
  return [
    for (var i = 0; i < 120; i++)
      HalSample(
        id: i,
        timestamp: t.startedAt.add(step * i),
        source: 'hal',
        name: name,
        numericValue: 60 + 90 * math.sin(i / 9),
        tripId: trip,
      )
  ];
}

class _Db implements AppDatabase {
  @override
  int get schemaVersion => 41;
  @override
  Future<List<Trip>> getRecentTrips({int limit = 50}) async => _trips;
  // v0.2.58+257: родитель сцены этого метода может не знать.
  Future<Map<int, double>> tripSpreads({int? tripId}) async =>
      {for (final t in _trips) t.id: 128};
  @override
  Future<List<Trip>> getAllTrips() async => _trips;
  @override
  Future<Trip?> getTrip(int id) async =>
      _trips.firstWhere((t) => t.id == id);
  @override
  Future<List<Trip>> getTripsInRange(DateTime from, DateTime to) async =>
      _trips.reversed.toList();
  @override
  Future<List<Snapshot>> getSnapshotsInRange(
          DateTime from, DateTime to) async =>
      _snaps;
  @override
  Future<List<SohHistoryData>> getSohHistoryInRange(
          DateTime from, DateTime to) async =>
      _soh;
  @override
  Future<List<SohHistoryData>> sohHistoryForSync() async => _soh;
  @override
  Future<List<HalSample>> getHalSamplesForTripByName(
          int tripId, String name) async =>
      _curve(tripId, name);
  @override
  Future<List<HalSample>> getHalSpeedSamplesForTrip(int tripId) async =>
      _curve(tripId, 'speed');
  @override
  Future<List<Sample>> getSamplesForTrip(int tripId,
          {String? ecuTx, String? did}) async =>
      const [];
  @override
  Future<TripSeriesRow?> getTripSeriesForChart(
          int tripId, String series) async =>
      null;
  @override
  Future<int> countAllSnapshots() async => 123456;
  @override
  Future<int> countAllSamples() async => 1234567;
  @override
  Future<int> countAllHalSamples() async => 12345678;
  @override
  Future<int> countAllSweepRuns() async => 1234;
  @override
  Future<int> countAllLiveLogSessions() async => 1234;
  @override
  Future<List<BatteryDay>> getBatteryDays() async => _days;
  @override
  Future<List<Charge>> getCharges() async => const [];
  @override
  Future<List<PassportTrip>> passportTrips() async => const [];
  @override
  Future<List<PassportSnapshot>> passportSnapshots() async => [
        for (final s in _snaps)
          (
            ts: s.capturedAt,
            soc: s.soc,
            soh: s.soh,
            odometerKm: s.odometer,
            spreadMv: s.cellSpread,
            tempC: s.batteryTempC,
            chargeKw: null,
            inTrip: true,
          )
      ];
  @override
  Future<List<AtlasSnapshotRow>> getAtlasSnapshotsForGrid(
          {required int maxBand}) async =>
      _atlas;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Все диапазоны скоростей и пять окон температуры.
final List<AtlasSnapshotRow> _atlas = [
  for (var band = 40; band <= 160; band += 10)
    for (var w = -20; w <= 30; w += 10)
      if ((band + w) % 3 != 0)
        for (var n = 0; n < 3; n++)
          AtlasSnapshotRow(
            id: band * 1000 + (w + 50) * 10 + n,
            clientUuid: 'a$band$w$n',
            sessionUid: 's$band$w$n',
            source: 'hu',
            bandKmh: band,
            tempWindowC: w,
            kwh100: 8 + band * band / 1000 + (20 - w) / 8 + n * 0.4,
            steadySeconds: 120,
            startedAt: DateTime(2026, 5 + n, 1),
            frozenAt: DateTime(2026, 5 + n, 1, 1),
            updatedAt: DateTime(2026, 9),
          ),
];

class _Conn extends FakeConnection {
  _Conn({super.isCharging, super.chargingPowerKw})
      : super(
          status: ConnectionStatus.connected,
          socPrecisePct: 64.8,
          packCellCount: 136,
          packModuleCount: 10,
          hvBusV: 451.6,
          packVoltageFromCells: 451.6,
        );
  final AppDatabase _db = _Db();
  @override
  AppDatabase get db => _db;
  @override
  List<ChargingSample> get chargingHistory => isCharging ? _charging : const [];
  @override
  DateTime? get chargingSessionStartedAt =>
      DateTime.now().subtract(const Duration(minutes: 40, seconds: 20));
  @override
  double? get chargingSessionStartSocPct => 9.8;
  @override
  double? get chargedThisChargingSessionKwh => 36.4;
  @override
  bool get chargingSessionFromStart => true;
  @override
  bool get chargingSessionSawDongle => true;
  @override
  bool get isBleConnected => true;
  @override
  double? get socGainedThisChargingSessionPct => 55;
}

final List<ChargingSample> _charging = [
  for (var i = 0; i < 80; i++)
    ChargingSample(
      time: _today.subtract(Duration(seconds: (80 - i) * 30)),
      powerKw: 142.5 - i * 0.8,
      socPct: 9.8 + i * 0.7,
      hvBusV: 440.0 + i / 8,
      cellMinMv: 3310 + i,
      cellMaxMv: 3322 + i * 2,
      tempC: 12 + i / 4,
    )
];

/// Голова в P, зарядка DC.
class _ChargingHal extends HeadUnitHal {
  @override
  bool get halChargingActive => true;
  @override
  double? get halGear => 1;
}

class _ParkedHal extends HeadUnitHal {
  @override
  double? get halGear => 1;
}

class _BatteryDays extends ChangeNotifier implements BatteryDaysService {
  static const _alerts = <BatteryAlert>[
    (
      kind: BatteryAlertKind.insulation,
      day: '2026-12-23',
      value: 8.2,
      usual: 17.4
    ),
    (
      kind: BatteryAlertKind.spread,
      day: '2026-12-23',
      value: 128,
      usual: 14
    ),
  ];
  @override
  List<BatteryAlert> get alerts => _alerts;
  @override
  List<BatteryAlert> get openAlerts => _alerts;
  @override
  Future<bool> tick() async => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _BatteryCode implements BatteryCodeService {
  @override
  String? get code => '0ABCBCD1E234FGF610000001';
  @override
  Future<BatteryInfo?> info() async => (made: DateTime(2025, 6), type: 'LFP');
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Links extends ChangeNotifier implements PassportLinksService {
  @override
  List<PassportLink>? get links => [
        for (final i in [2, 1])
          PassportLink(
            id: '$i',
            clientUuid: null,
            url: 'https://carbridge.neardo.work/p/${'x' * 32}',
            computedAt: DateTime(2026, 12, 20 + i),
            expiresAt: DateTime(2027, 1, 19 + i),
          )
      ];
  @override
  bool get busy => false;
  @override
  String? get error => 'too_many_links';
  @override
  Future<void> refresh() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Cloud extends FakeCloudSync {
  @override
  bool get isInitialized => true;
  @override
  bool get enabled => true;
  @override
  String? get vehDescMake => 'Toyota';
  @override
  String? get vehDescModel => 'bZ5';
  @override
  CloudSyncStats get stats => const CloudSyncStats();
  @override
  CloudRestoreStatus get restoreStatus => CloudRestoreStatus.idle;
  @override
  CloudPairingStatus get pairingStatus => CloudPairingStatus.idle;
  @override
  bool get restorePending => false;
  @override
  bool get restoreWillContinue => false;
  @override
  bool get isRestoring => false;
  @override
  bool get uuidMapInitialDone => true;
  @override
  bool get hasVehicleDescriptor => true;
  @override
  bool get pairMintedFresh => false;
  @override
  bool get accountNeedsAttention => false;
  @override
  Map<String, int> get uuidMapWatermarks => const {'trips': 12345};
  @override
  int get pairSecondsLeft => 0;
  @override
  int get restoreSince => 0;
  @override
  int get cursorTrip => 12345;
  @override
  int get cursorSnapshot => 123456;
  @override
  int get cursorSweep => 1234;
  @override
  int get cursorLiveLog => 1234;
  @override
  int get cursorCanMonitor => 1234;
  @override
  int get pushedTripCount => 12345;
  @override
  int get pullCursor => 1234567;
  @override
  int get lastPullTrips => 12;
  @override
  int get lastPullTripsUpdated => 3;
  @override
  int get lastPullSnaps => 1234;
  @override
  int get lastPullAtlas => 12;
  @override
  int get lastPullReveals => 1;
  @override
  String get baseUrl => 'https://carbridge.neardo.work';
}

class _Auth extends ChangeNotifier implements AccountAuthService {
  @override
  AccountAuthStatus get status => AccountAuthStatus.signedIn;
  @override
  String? get email => 'very.long.owner.name@some-company-domain.example';
  @override
  bool get busy => false;
  @override
  bool get isInitialized => true;
  @override
  bool get isSignedIn => true;
  @override
  bool get devicesLoading => false;
  @override
  int get resendSecondsLeft => 0;
  @override
  int get lockSecondsLeft => 0;
  @override
  Future<void> fetchDevices() async {}
  @override
  List<AccountDevice> get devices => [
        for (final (i, k, n) in const [
          (1, 'headunit', 'Toyota bZ5, голова с очень длинным названием'),
          (2, 'phone', 'Samsung Galaxy S24 Ultra 5G Dual SIM'),
        ])
          AccountDevice(
            id: 'd$i',
            vehicleId: 'v1',
            kind: k,
            displayName: n,
            lastClientVersion: '0.2.55+254',
            lastHeartbeatAt: DateTime(2026, 12, 24, 10),
          )
      ];
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Speed extends ChangeNotifier implements SpeedProfileService {
  @override
  int get atlasRevision => 1;
  @override
  double? get currentAtlasTempC => 7;
  @override
  List<AtlasPendingCell> atlasPendingCells() => const [];
  @override
  List<({int band, double timeS, double? kwh100})> atlasLiveBands() => const [
        (band: 100, timeS: 118, kwh100: 20.4),
        (band: 120, timeS: 1234, kwh100: 127.8),
      ];
  @override
  int get unrevealedCount => 0;
  @override
  double get atlasSessionDistKm => 1033.8;
  @override
  bool get atlasHasUnseenGain => false;
  @override
  int get sessionMinutes => 2885;
  @override
  double get atlasGainedTotalS => 0;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Maintenance implements DbMaintenance {
  @override
  Future<DbStorageInfo> storageInfo() async => (
        bytes: 1234567890,
        oldest: DateTime(2026, 5, 25),
        lastCleanAt: DateTime(2026, 12, 24, 3, 15),
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

List<SingleChildWidget> _providers(
        {HalTelemetryService? hal, ConnectionService? conn}) =>
    [
      ChangeNotifierProvider<ConnectionService>.value(value: conn ?? _Conn()),
      ChangeNotifierProvider<HalTelemetryService>.value(
          value: hal ?? _ParkedHal()),
      ChangeNotifierProvider<HalTelemetryService?>.value(
          value: hal ?? _ParkedHal()),
      ChangeNotifierProvider<LocaleService>.value(value: LocaleService()),
      ChangeNotifierProvider<CostSettings>.value(value: CostSettings()),
      ChangeNotifierProvider<CloudSyncService>.value(value: _Cloud()),
      ChangeNotifierProvider<AccountAuthService>.value(value: _Auth()),
      ChangeNotifierProvider<BatteryDaysService>.value(value: _BatteryDays()),
      ChangeNotifierProvider<PassportLinksService>.value(value: _Links()),
      ChangeNotifierProvider<SpeedProfileService>.value(value: _Speed()),
      Provider<BatteryCodeService>.value(value: _BatteryCode()),
      Provider<DbMaintenance>.value(value: _Maintenance()),
    ];

typedef _Scene = ({
  String name,
  List<GoldenDevice> on,
  Widget Function(GoldenDevice d) body,
  List<SingleChildWidget> Function() providers,
});

final List<_Scene> _scenes = [
  (
    name: 'dashboard_alert',
    on: const [kBz5],
    // Как в charging_banner.dart: карточка сверху отнимает высоту у экрана.
    body: (_) => const Scaffold(
        body: Column(children: [
      SafeArea(bottom: false, child: BatteryAlertCard()),
      Expanded(child: DashboardWideScreen()),
    ])),
    providers: _providers,
  ),
  (
    name: 'battery_passport',
    on: kDevices,
    body: (_) => const BatteryPassportScreen(),
    providers: _providers,
  ),
  (
    name: 'account',
    on: kDevices,
    body: (_) => const AccountScreen(),
    providers: _providers,
  ),
  (
    name: 'history',
    on: kDevices,
    // Голова BZ5: слева список, справа панель выбранной поездки.
    body: (d) => Scaffold(
        body: d == kBz5 ? const HistoryWideScreen() : const HistoryScreen()),
    providers: _providers,
  ),
  (
    name: 'trip_detail',
    on: kDevices,
    body: (_) => const TripDetailScreen(tripId: 1),
    providers: _providers,
  ),
  (
    name: 'charging',
    on: kDevices,
    body: (_) => const Scaffold(body: SafeArea(child: ChargingViewWide())),
    providers: () => _providers(
        hal: _ChargingHal(),
        conn: _Conn(isCharging: true, chargingPowerKw: 142.5)),
  ),
  (
    name: 'trends',
    on: kDevices,
    body: (_) => const Scaffold(body: SafeArea(child: TrendsScreen())),
    providers: _providers,
  ),
  (
    name: 'data_management',
    on: kDevices,
    body: (_) => const DataManagementScreen(),
    providers: _providers,
  ),
  (
    name: 'atlas_screen',
    on: kDevices,
    body: (d) => d == kBz5 ? const AtlasWideScreen() : const AtlasScreen(),
    providers: _providers,
  ),
  (
    name: 'speed_profile',
    on: const [kBz5, kBz3],
    body: (_) => const Scaffold(body: SafeArea(child: SpeedProfileScreen())),
    providers: _providers,
  ),
  (
    name: 'diagnostics',
    on: kDevices,
    body: (_) => const DiagnosticsScreen(),
    providers: _providers,
  ),
  (
    name: 'app_diag',
    on: kDevices,
    body: (_) => const AppDiagScreen(),
    providers: _providers,
  ),
];

void main() {
  setUpAll(loadGoldenFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ru');
  });

  for (final light in goldenThemes) {
    for (final s in _scenes) {
      for (final d in s.on) {
        testWidgets('${s.name} ${d.name}${themeTag(light)}', (tester) async {
          // Каналы машины молчат: ответов платформы в сцене нет.
          for (final c in const ['bz5_companion/native_car', 'bz5/theme']) {
            tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(MethodChannel(c), (_) async => null);
          }
          await pumpGolden(tester,
              device: d,
              light: light,
              scaffold: false,
              providers: s.providers(),
              body: s.body(d));
          await tester.pump(const Duration(milliseconds: 500));
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile(goldenPath(s.name, d, light: light)));
          // Таймеры экрана снимаются до конца теста.
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  }
}
