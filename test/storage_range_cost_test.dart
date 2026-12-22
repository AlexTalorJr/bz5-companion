// v0.2.52+251 — срок хранения и размер базы (DbMaintenance), расход для
// запаса хода (RangeEstimate), цена с датой начала (CostSettings), снимки
// для облака одним запросом, известные неисправности. База в памяти.
@Timeout(Duration(seconds: 60))
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/services/car_status_service.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/db_maintenance.dart';
import 'package:bz5_companion/services/range_estimate.dart';
import 'package:bz5_companion/services/trend_aggregator.dart';

Future<void> _hal(AppDatabase db, DateTime t, {String? raw}) =>
    db.into(db.halSamples).insert(HalSamplesCompanion.insert(
        timestamp: t, source: 'hal', rawHex: Value(raw)));

Future<int> _trip(AppDatabase db, DateTime start,
        {double? km, double? kwh, bool open = false}) =>
    db.into(db.trips).insert(TripsCompanion.insert(
        startedAt: start,
        endedAt: Value(open ? null : start.add(const Duration(hours: 1))),
        distanceKm: Value(km),
        energyUsedKwh: Value(kwh)));

void main() {
  final log = <String>[];
  late DebugPrintCallback was;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    log.clear();
    was = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => log.add(m ?? '');
  });
  tearDown(() => debugPrint = was);

  group('расход за 100 км', () {
    test('окно ровно 100 км, последняя поездка частью', () {
      final c = RangeEstimate.consumption(
          [(km: 60, kwh: 12), (km: 80, kwh: 8), (km: 500, kwh: 200)]);
      expect(c, closeTo(16, 1e-9)); // 12 + 8 × 40/80
    });
    test('текущая поездка первая, без измерений не мешает', () {
      expect(
          RangeEstimate.consumption([(km: 100, kwh: 20)], km: 50, kwh: 5),
          closeTo(15, 1e-9));
      expect(RangeEstimate.consumption([(km: 100, kwh: 20)], km: 0, kwh: 0.2),
          closeTo(20, 1e-9));
      expect(RangeEstimate.consumption([(km: 100, kwh: 20)], km: 3),
          closeTo(20, 1e-9));
    });
    test('мало пути или нелепое число — null', () {
      expect(RangeEstimate.consumption(const []), isNull);
      expect(RangeEstimate.consumption([(km: 19.9, kwh: 4)]), isNull);
      expect(RangeEstimate.consumption([(km: 100, kwh: 60)]), isNull);
      expect(RangeEstimate.consumption([(km: 100, kwh: 4)]), isNull);
    });
    test('история из базы: закрытые, с энергией, новые первыми', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final d = DateTime(2026, 12, 1);
      await _trip(db, d, km: 10, kwh: 2);
      await _trip(db, d.add(const Duration(days: 2)), km: 30, kwh: 6);
      await _trip(db, d.add(const Duration(days: 1)), km: 20, kwh: 4);
      await _trip(db, d.add(const Duration(days: 3)), km: 5);
      await _trip(db, d.add(const Duration(days: 4)), km: 9, kwh: 3, open: true);
      final rows = await db.watchRecentDrives().first;
      expect([for (final r in rows) r.km], [30, 20, 10]);
      await db.close();
    });
  });

  group('срок хранения', () {
    late AppDatabase db;
    var parked = true;
    late DbMaintenance m;
    DbMaintenance maint(DateTime? before) => DbMaintenance(db,
        canCompact: () => parked, lastSampleBefore: before);
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      parked = true;
      m = maint(DateTime.now());
    });
    tearDown(() => db.close());

    test('перед экспортом удаляет старое, дата чистки видна', () async {
      SharedPreferences.setMockInitialValues({DbMaintenance.retentionKey: 7});
      final now = DateTime.now();
      await _hal(db, now.subtract(const Duration(days: 26)));
      await _hal(db, now.subtract(const Duration(days: 8)));
      await _hal(db, now.subtract(const Duration(days: 6)));
      await _hal(db, now);
      await m.beforeExport();
      expect(await db.countAllHalSamples(), 2);
      final info = await m.storageInfo();
      expect(info.lastCleanAt, isNotNull);
      expect(now.difference(info.oldest!).inDays, 6);
      expect(info.bytes, greaterThan(0));
      expect(log.where((l) => l.contains('cleaned (export) 2 rows')),
          hasLength(1));
    });

    test('срок 0 — ничего не удаляется', () async {
      await _hal(db, DateTime(2020));
      expect(await m.setRetentionDays(0), 0);
      expect(await db.countAllHalSamples(), 1);
    });

    test('смена срока действует сразу', () async {
      final now = DateTime.now();
      await _hal(db, now.subtract(const Duration(days: 40)));
      await _hal(db, now);
      expect(await m.setRetentionDays(30), 1);
      final p = await SharedPreferences.getInstance();
      expect(p.getInt(DbMaintenance.retentionKey), 30);
    });

    test('часы впереди замеров не стирают свежее', () async {
      SharedPreferences.setMockInitialValues({DbMaintenance.retentionKey: 7});
      // Прошлый запуск кончился месяц назад, а новые строки уже помечены
      // «сейчас»: часы могли убежать.
      final last = DateTime.now().subtract(const Duration(days: 30));
      await _hal(db, last.subtract(const Duration(days: 9)));
      await _hal(db, last.subtract(const Duration(days: 1)));
      await _hal(db, last);
      await _hal(db, DateTime.now());
      await maint(last).beforeExport();
      expect(await db.countAllHalSamples(), 3);
      await maint(null).beforeExport();
      expect(await db.countAllHalSamples(), 3);
    });

    test('поездка без графиков в облаке держит свои замеры', () async {
      final now = DateTime.now();
      DateTime ago(int d) => now.subtract(Duration(days: d));
      await _trip(db, ago(20));
      await _trip(db, ago(12));
      for (final d in [20, 11, 1]) {
        await _hal(db, ago(d));
      }
      SharedPreferences.setMockInitialValues(
          {DbMaintenance.retentionKey: 7, DbMaintenance.seriesWatermarkKey: 1});
      await m.beforeExport();
      expect(await db.countAllHalSamples(), 2); // 20-й день ушёл
      SharedPreferences.setMockInitialValues(
          {DbMaintenance.retentionKey: 7, DbMaintenance.seriesWatermarkKey: 2});
      await m.beforeExport();
      expect(await db.countAllHalSamples(), 1);
    });

    test('изоляция хранится месяц', () async {
      final now = DateTime.now();
      for (final d in [40, 20, 1]) {
        await db.into(db.halSamples).insert(HalSamplesCompanion.insert(
            timestamp: now.subtract(Duration(days: d)),
            source: 'hal',
            name: const Value('insulation_resistance')));
      }
      await _hal(db, now.subtract(const Duration(days: 2)));
      expect(await m.setRetentionDays(7), 1);
      expect(await db.countAllHalSamples(), 3);
      final info = await m.storageInfo();
      expect(now.difference(info.oldest!).inDays, 2);
    });

    test('изоляция: месяц — от опоры, а не от убежавших часов', () async {
      // «Сейчас» ушло на 400 суток от прошлого запуска.
      final last = DateTime.now().subtract(const Duration(days: 400));
      for (final d in [20, 1]) {
        await db.into(db.halSamples).insert(HalSamplesCompanion.insert(
            timestamp: last.subtract(Duration(days: d)),
            source: 'hal',
            name: const Value('insulation_resistance')));
      }
      SharedPreferences.setMockInitialValues({DbMaintenance.retentionKey: 7});
      await maint(last).beforeExport();
      expect(await db.countAllHalSamples(), 2);
    });

    test('сжатие — когда пусто много и только на стоянке', () async {
      SharedPreferences.setMockInitialValues({DbMaintenance.retentionKey: 7});
      final old = DateTime.now().subtract(const Duration(days: 20));
      final big = 'A' * 1000000;
      for (var i = 0; i < 30; i++) {
        await _hal(db, old, raw: big);
      }
      await _hal(db, DateTime.now());
      parked = false;
      await m.beforeExport();
      final before = await db.fileUsage();
      expect(before.freeBytes, greaterThan(20 * 1024 * 1024));
      parked = true;
      await m.beforeExport();
      final after = await db.fileUsage();
      expect(after.bytes, lessThan(before.bytes ~/ 5));
      expect(await db.countAllHalSamples(), 1);
    });

    test('порог сжатия', () {
      const mb = 1024 * 1024;
      expect(DbMaintenance.worthCompacting(230 * mb, 170 * mb), isTrue);
      expect(DbMaintenance.worthCompacting(60 * mb, 19 * mb), isFalse);
      expect(DbMaintenance.worthCompacting(230 * mb, 40 * mb), isFalse);
    });
  });

  test('снимки для облака: выше курсора и из списка, без повторов', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    for (var i = 0; i < 6; i++) {
      await db.insertSnapshot(
          SnapshotsCompanion.insert(capturedAt: DateTime(2026, 12, 1, i)));
    }
    final ids = [
      for (final s in await db.snapshotsToSend(4, {2, 5, 99})) s.id
    ];
    expect(ids, [2, 5, 6]);
    await db.close();
  });

  group('цена с датой', () {
    final day = DateTime(2026, 12, 10);
    Future<CostSettings> load() async {
      final c = CostSettings();
      await c.load();
      return c;
    }

    test('прежняя одна цена действует на всё время', () async {
      SharedPreferences.setMockInitialValues({'cost_per_kwh': 0.32});
      final c = await load();
      expect(c.isConfigured, isTrue);
      expect(c.priceAt(DateTime(2021)), 0.32);
    });

    test('новая цена не трогает прошлое и переживает перезапуск', () async {
      SharedPreferences.setMockInitialValues({'cost_per_kwh': 0.32});
      await (await load()).setCost(0.40, from: day);
      final c = await load();
      expect(c.priceAt(day.subtract(const Duration(seconds: 1))), 0.32);
      expect(c.priceAt(day), 0.40);
      expect(c.costPerKwh, 0.40);
      final p = await SharedPreferences.getInstance();
      expect(p.getDouble('cost_per_kwh'), 0.40);
    });

    test('более ранний день не трогает поздние, null — для всех', () async {
      SharedPreferences.setMockInitialValues({'cost_per_kwh': 0.32});
      final c = await load();
      await c.setCost(0.40, from: day);
      await c.setCost(0.50, from: day.subtract(const Duration(days: 5)));
      expect(c.history.map((e) => e.price), [0.32, 0.50, 0.40]);
      expect(c.costPerKwh, 0.40);
      await c.setCost(0.45, from: day);
      expect(c.history.map((e) => e.price), [0.32, 0.50, 0.45]);
      await c.setCost(0.35);
      expect(c.priceAt(DateTime(2021)), 0.35);
      expect(c.history, hasLength(1));
      await c.setCost(0);
      expect(c.isConfigured, isFalse);
    });

    test('архив прежней версии со своей ценой: список не подходит', () async {
      SharedPreferences.setMockInitialValues(
          {'cost_per_kwh': 0.28, 'cost_history': '[[0,0.32],[1000,0.4]]'});
      final c = await load();
      expect(c.history, hasLength(1));
      expect(c.priceAt(DateTime(2026)), 0.28);
    });

    test('месяцы в «Динамике» — по цене своего дня', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      await _trip(db, DateTime(2026, 11, 5), km: 50, kwh: 10);
      await _trip(db, DateTime(2026, 12, 15), km: 50, kwh: 10);
      SharedPreferences.setMockInitialValues({'cost_per_kwh': 0.3});
      final c = await load();
      await c.setCost(0.5, from: day);
      final a = TrendAggregator.build(await db.getAllTrips(),
          priceAt: c.priceAt, bucket: TrendBucket.month);
      expect(a.costPerMonth.map((b) => b.value), [3.0, 5.0]);
      expect(a.totalCostMoney, closeTo(8, 1e-9));
      await db.close();
    });
  });

  group('неисправности', () {
    const raw = '[{"mIssueId":8,"mIssueColor":2,"mIssueTime":1766400000000},'
        '{"mIssueId":12}]';
    CarStatus st(int n, String? r, Set<String> known) => CarStatus(
        available: true,
        issueNum: n,
        issueRaw: r,
        issues: CarIssue.parse(r),
        knownIds: known);

    test('разбор списка', () {
      final l = CarIssue.parse(raw)!;
      expect(l.map((i) => i.id), ['8', '12']);
      expect(l.first.since, isNotNull);
      expect(l.last.color, isNull);
      expect(CarIssue.parse('[]'), isEmpty);
      expect(CarIssue.parse('не список'), isNull);
    });
    test('известные — только когда отмечены все и список полный', () {
      expect(st(2, raw, {'8', '12'}).allIssuesKnown, isTrue);
      expect(st(2, raw, {'8'}).allIssuesKnown, isFalse);
      expect(st(3, raw, {'8', '12'}).allIssuesKnown, isFalse);
      expect(st(1, 'x', {'8'}).allIssuesKnown, isFalse);
      expect(st(0, '[]', {'8'}).allIssuesKnown, isFalse);
    });
    test('просроченное ТО — отрицательный остаток', () {
      const s = CarStatus(available: true, maintenanceMileThresholdKm: 20001);
      expect(s.remainingKmToService(20301), -300);
      expect(s.remainingKmToService(null), isNull);
    });
  });
}
