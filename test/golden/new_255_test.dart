// v0.2.56+255 — сцены: карточка про облако и вход в пустой «Истории», экран
// облака до регистрации, вход по email, «Батарея» без адаптера и на морозе,
// правый столбец «Автомобиля» на BZ5 с паспортом.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/screens/account.dart';
import 'package:bz5_companion/screens/cells.dart';
import 'package:bz5_companion/screens/history.dart';
import 'package:bz5_companion/screens/settings.dart';
import 'package:bz5_companion/screens/wide/dashboard_wide.dart';
import 'package:bz5_companion/screens/wide/history_wide.dart';
import 'package:bz5_companion/services/account_auth_service.dart';
import 'package:bz5_companion/services/cloud_hint.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/locale_service.dart';

import 'support/fakes.dart';
import 'support/golden_harness.dart';

Trip _trip(int id) {
  final start = DateTime(2026, 12, 25 - id, 8, 5);
  return Trip(
    id: id,
    clientUuid: 't$id',
    startedAt: start,
    endedAt: start.add(const Duration(minutes: 58)),
    sampleCount: 2280,
    startSoc: 78.5,
    endSoc: 61.5,
    minSoc: 61.5,
    maxSoc: 78.5,
    startOdometer: 13412.3 - id * 100,
    endOdometer: 13470.3 - id * 100,
    distanceKm: 58,
    energyUsedKwh: 11.1,
    avgConsumptionKwh100km: 19.1,
    minBatteryTempC: -19,
    maxBatteryTempC: -4.6,
    maxCellSpreadMv: 12,
    source: 'hal',
  );
}

class _Db implements AppDatabase {
  _Db(this.rows);
  final List<Trip> rows;
  @override
  Future<List<Trip>> getRecentTrips({int limit = 50}) async =>
      rows.take(limit).toList();
  // v0.2.58+257: родитель сцены этого метода может не знать.
  Future<Map<int, double>> tripSpreads({int? tripId}) async =>
      {for (final t in rows) t.id: 9};
  @override
  Future<Trip?> getTrip(int id) async =>
      rows.where((t) => t.id == id).firstOrNull;
  // Графиков поездки в сцене нет: запросы не отвечают.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _Conn extends FakeConnection {
  _Conn({List<Trip> trips = const []}) : db = _Db(trips);
  @override
  final AppDatabase db;
}

class _CloudOff extends FakeCloudSync {
  _CloudOff() : super(isRegistered: false, status: CloudSyncStatus.disconnected);
  @override
  bool get isInitialized => true;
  @override
  bool get isRestoring => false;
}

class _SignedOut extends ChangeNotifier implements AccountAuthService {
  @override
  AccountAuthStatus get status => AccountAuthStatus.signedOut;
  @override
  bool get isInitialized => true;
  @override
  bool get isSignedIn => false;
  @override
  bool get busy => false;
  @override
  bool get devicesLoading => false;
  @override
  int get resendSecondsLeft => 0;
  @override
  int get lockSecondsLeft => 0;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Phone extends HalTelemetryService {
  @override
  bool get canUseHal => false;
  @override
  bool get platformProbed => true;
}

/// Голова на стоянке, мороз: −4,6 °C в батарее.
class _Cold extends CellsHal {
  @override
  double? get halGear => 1;
  @override
  bool get useHalForBatteryTemp => true;
  @override
  double? get halBatteryTempC => -4.6;
}

HalTelemetryService _halOf(GoldenDevice d) =>
    d == kPhone ? _Phone() : _Cold();

List<SingleChildWidget> _providers(GoldenDevice d,
    {List<Trip> trips = const [], HalTelemetryService? hal}) {
  final h = hal ?? _halOf(d);
  return [
    ChangeNotifierProvider<ConnectionService>.value(value: _Conn(trips: trips)),
    ChangeNotifierProvider<HalTelemetryService>.value(value: h),
    ChangeNotifierProvider<HalTelemetryService?>.value(value: h),
    ChangeNotifierProvider<LocaleService>.value(value: LocaleService()),
    ChangeNotifierProvider<CostSettings>.value(value: CostSettings()),
    ChangeNotifierProvider<CloudSyncService>.value(value: _CloudOff()),
    ChangeNotifierProvider<AccountAuthService>.value(value: _SignedOut()),
    ChangeNotifierProvider<CloudHintService>(
        create: (_) => CloudHintService()..load()),
  ];
}

Widget _history(GoldenDevice d) => Scaffold(
    body: d == kBz5 ? const HistoryWideScreen() : const HistoryScreen());

void main() {
  setUpAll(loadGoldenFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ru');
  });

  Future<void> shot(String name, GoldenDevice d, bool light) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(goldenPath(name, d, light: light)));

  for (final light in goldenThemes) {
    for (final d in kDevices) {
      testWidgets('history_hint ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: _providers(d, trips: [_trip(1), _trip(2), _trip(3)]),
            body: _history(d));
        expect(find.text('Сохранять в облаке'), findsOneWidget);
        await shot('history_hint', d, light);
        await tester.tap(find.text('Не сейчас'));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(find.text('Сохранять в облаке'), findsNothing);
        await shot('history_hint_later', d, light);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('history_empty ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: _providers(d),
            body: _history(d));
        expect(find.text('Сохранять в облаке'), findsNothing);
        await shot('history_empty', d, light);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('cloud_off ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: _providers(d),
            body: const CloudServicesScreen());
        expect(find.text('Аккаунт'), findsNothing);
        await tester.tap(find.text('Другие способы'));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        await shot('cloud_off', d, light);
      });

      testWidgets('sign_in ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: _providers(d),
            body: const AccountScreen());
        await shot('sign_in', d, light);
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final d in const [kPhone, kBz3]) {
      testWidgets('cells_cold ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: _providers(d, hal: _Cold()),
            body: const CellsScreen());
        expect(find.text('−5°C'), findsOneWidget);
        await shot('cells_cold', d, light);
      });

      testWidgets('cells_none ${d.name}${themeTag(light)}', (tester) async {
        await pumpGolden(tester,
            device: d,
            light: light,
            scaffold: false,
            providers: _providers(d, hal: _Phone()),
            body: const CellsScreen());
        expect(find.text('Паспорт батареи'), findsOneWidget);
        await shot('cells_none', d, light);
      });
    }

    testWidgets('dashboard_cold bz5${themeTag(light)}', (tester) async {
      // Машина отвечает «исправна»: карточка состояния — под паспортом.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('bz5_companion/native_car'),
          (call) async => call.method == 'queryCarStatus'
              ? {
                  'available': true,
                  'kv': {
                    'car_status_issue_num': '0',
                    'car_status_maintenance_mile': '20001',
                  },
                }
              : null);
      await pumpGolden(tester,
          device: kBz5,
          light: light,
          providers: _providers(kBz5),
          body: SizedBox(
              width: kBz5.dp.width,
              height: kBz5.dp.height,
              child: const DashboardWideScreen()));
      expect(find.text('Паспорт батареи'), findsOneWidget);
      await shot('dashboard_cold', kBz5, light);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
