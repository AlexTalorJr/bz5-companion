// v0.2.54+253 — вид старых зарядок, дневные итоги батареи и их обмен,
// предупреждения, цена скорости, разбор поездки, паспорт. Числа взяты из
// экспортов 22 и 23.12 (BZ5 и BZ3).
@Timeout(Duration(seconds: 120))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/atlas_projection.dart';
import 'package:bz5_companion/data/battery_day_codec.dart';
import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/data/dilink_vehicles.dart';
import 'package:bz5_companion/data/passport_rows.dart';
import 'package:bz5_companion/services/battery_alerts.dart';
import 'package:bz5_companion/services/battery_day_calc.dart';
import 'package:bz5_companion/services/battery_day_sync.dart';
import 'package:bz5_companion/services/battery_days.dart';
import 'package:bz5_companion/services/battery_passport.dart';
import 'package:bz5_companion/services/battery_passport_pdf.dart';
import 'package:bz5_companion/services/charge_deriver.dart';
import 'package:bz5_companion/services/charge_journal.dart';
import 'package:bz5_companion/services/db_maintenance.dart';
import 'package:bz5_companion/services/trip_reason.dart';

final _t0 = DateTime(2026, 12, 20, 12);
DateTime _m(num min) =>
    _t0.add(Duration(milliseconds: (min * 60000).round()));

int _id = 0;
BatterySignal _s(DateTime t, String name, double v) =>
    (id: ++_id, ts: t, name: name, v: v, tripId: null);

/// Минуты спокойной стоянки: пара ячеек, номера, ток и заряд раз в 10 с.
List<BatterySignal> _rest(DateTime from, int minutes,
        {double lo = 3.300, double hi = 3.306, double amps = 1, double soc = 60,
        double cell = 133}) =>
    [
      for (var i = 0; i < minutes * 6; i++) ...[
        _s(from.add(Duration(seconds: i * 10)), 'soc_precise', soc),
        _s(from.add(Duration(seconds: i * 10)), 'battery_temp_bigdata', 7),
        _s(from.add(Duration(seconds: i * 10)), 'cell_idx_lowest', cell),
        _s(from.add(Duration(seconds: i * 10)), 'cell_idx_highest', 31),
        _s(from.add(Duration(seconds: i * 10)), 'cell_v_lowest', lo),
        _s(from.add(Duration(seconds: i * 10)), 'cell_v_highest', hi),
        _s(from.add(Duration(seconds: i * 10)), 'pack_current', amps),
      ]
    ];

BatteryDayCalc _calc(Iterable<BatterySignal> s) {
  final c = BatteryDayCalc();
  s.forEach(c.add);
  return c;
}

BatteryDay _day(int n,
        {double? ins = 17.4,
        int insN = 600,
        double? mid = 7,
        int midN = 200,
        double temp = 4,
        int ver = 1,
        String? lowest,
        int samples = 700}) =>
    BatteryDay(
      id: n,
      day: batteryDayKey(DateTime(2026, 12, 1).add(Duration(days: n))),
      calcVersion: ver,
      samples: samples,
      restSamples: 250,
      restSpreadMv: mid,
      restSpreadMidMv: mid,
      restSpreadBySoc: encodeBySoc([
        for (var i = 0; i < 10; i++) i == 5 ? (midN, mid) : (0, null)
      ]),
      batteryTempC: temp,
      lowestCells: lowest ?? '{"133":30,"129":28,"85":40}',
      highestCells: '{"31":60,"32":40}',
      cellMinV: 2.9,
      cellMaxV: 3.45,
      insulationMohm: ins,
      insulationMinMohm: 6.1,
      insulationSamples: insN,
      odometerKm: 13000.0 + n,
      dirty: true,
      rejected: false,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _id = 0;
  });

  group('вид старой зарядки', () {
    String kind(num a, num b, double kwh, List<PowerPoint> p,
            [List<({DateTime from, DateTime to})> others = const []]) =>
        chargeKindByPower(
            from: _m(a), to: _m(b), kwh: kwh, points: p, others: others);
    test('средняя мощность: 39,3 кВт·ч за 39 минут — быстрая', () {
      expect(kind(0, 39, 39.3, const []), 'dc');
      expect(kind(0, 600, 39.3, const []), 'unknown');
    });
    test('точка внутри границ, потом соседняя', () {
      expect(kind(0, 600, 30, [(ts: _m(5), kw: 2)]), 'ac');
      expect(kind(0, 600, 30, [(ts: _m(5), kw: 60)]), 'dc');
      expect(kind(0, 600, 30, [(ts: _m(-4), kw: 2)]), 'ac');
      expect(kind(0, 600, 30, [(ts: _m(-6), kw: 2)]), 'unknown');
      expect(kind(0, 600, 30, [(ts: _m(600.5), kw: 2)]), 'ac');
      expect(kind(0, 600, 30, [(ts: _m(602), kw: 2)]), 'unknown');
    });
    test('мощность соседней быстрой зарядки ночной не достаётся', () {
      expect(
          kind(0, 600, 30, [(ts: _m(-3), kw: 88)],
              [(from: _m(-30), to: _m(-2))]),
          'unknown');
    });
    test('журнал меняет только вид и помечает к отправке', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      await db.insertCharge(ChargesCompanion.insert(
          clientUuid: 'a',
          startedAt: _m(-600),
          endedAt: _m(-60),
          timesExact: false,
          socStart: 30,
          socEnd: 99,
          energyKwh: 47.8,
          energySource: 'bms',
          kind: 'unknown',
          kindOwner: const Value('dc'),
          measuredDirty: const Value(false)));
      await db.into(db.snapshots).insert(SnapshotsCompanion.insert(
          capturedAt: _m(-600), chargingPowerKw: const Value(1.99)));
      final j = ChargeJournal(db, canMeasure: () => true);
      await db.into(db.halSamples).insert(HalSamplesCompanion.insert(
          timestamp: _m(0),
          source: 'hal',
          name: const Value('gb_remaining_energy_kwh'),
          numericValue: const Value(50)));
      await j.tick();
      final c = (await db.getCharges()).single;
      expect(c.kind, 'ac');
      expect(c.kindOwner, 'dc');
      expect(c.energySource, 'bms');
      expect(c.energyKwh, 47.8);
      expect(c.measuredDirty, isTrue);
      await db.close();
    });
  });

  group('день батареи', () {
    test('медиана счётчика', () {
      final c = ValueCounts(10);
      expect(c.median, isNull);
      c.add(5);
      c.add(7);
      expect(c.median, 6);
      c.add(9, 3);
      expect(c.median, 9);
    });
    test('без нагрузки и под нагрузкой', () {
      final d = _calc([
        ..._rest(_m(0), 10),
        ..._rest(_m(20), 5, amps: 80, lo: 3.1, hi: 3.2),
      ]).totals.single;
      expect(d.samples, 90);
      expect(d.restSamples, 60);
      expect(d.restSpreadMv, closeTo(6, 0.01));
      expect(d.restSpreadMidMv, closeTo(6, 0.01));
      expect(d.restSpreadBySoc[6], (60, 6.0));
      expect(d.restSpreadBySoc[5].$1, 0);
      expect(d.lowestCells, {133: 60});
      expect(d.cellMinV, 3.1);
      expect(d.batteryTempC, 7);
    });
    test('100 % заряда — последний интервал, вне 40–80 не в середине', () {
      final d = _calc(_rest(_m(0), 5, soc: 100)).totals.single;
      expect(d.restSpreadBySoc[9].$1, 30);
      expect(d.restSpreadMidMv, isNull);
    });
    test('изоляция на быстрой зарядке и сразу после неё не считается', () {
      final d = _calc([
        ..._rest(_m(0), 1),
        _s(_m(2), 'insulation_resistance', 17.2),
        _s(_m(3), 'fh_charging_type', 11),
        _s(_m(4), 'insulation_resistance', 1.01),
        _s(_m(7), 'fh_charging_type', 11),
        _s(_m(11), 'insulation_resistance', 1.02),
        _s(_m(12), 'fh_charging_type', 8),
        _s(_m(12.05), 'insulation_resistance', 1.01),
        _s(_m(15), 'insulation_resistance', 17.4),
      ]).totals.single;
      expect(d.insulationSamples, 2);
      expect(d.insulationMinMohm, 17.2);
    });
    test('медленная зарядка изоляцию не прячет', () {
      final d = _calc([
        ..._rest(_m(0), 1),
        _s(_m(2), 'fh_charging_type', 9),
        _s(_m(3), 'insulation_resistance', 6.1),
      ]).totals.single;
      expect(d.insulationMinMohm, 6.1);
    });
    test('день без отсчётов ячеек не отдаётся', () {
      expect(_calc([_s(_m(0), 'insulation_resistance', 17)]).totals, isEmpty);
    });
    test('старый ток не считается, перепутанная пара тоже', () {
      expect(
          _calc([
            _s(_m(0), 'pack_current', 1),
            _s(_m(0.3), 'cell_v_lowest', 3.3),
            _s(_m(0.3), 'cell_v_highest', 3.31),
          ]).totals,
          isEmpty);
      expect(_calc(_rest(_m(0), 1, lo: 3.4, hi: 3.3)).totals, isEmpty);
    });
    test('часы назад: показания из будущего к строке не подставляются', () {
      final c = _calc([
        _s(_m(60), 'cell_v_lowest', 3.3),
        _s(_m(60), 'cell_v_highest', 3.31),
        _s(_m(0), 'pack_current', 1),
      ]);
      expect(c.totals, isEmpty);
    });
  });

  group('таблица дней', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());
    Future<void> put(Iterable<BatterySignal> l) => db.batch((b) {
          b.insertAll(db.halSamples, [
            for (final s in l)
              HalSamplesCompanion.insert(
                  timestamp: s.ts,
                  source: 'hal',
                  name: Value(s.name),
                  numericValue: Value(s.v))
          ]);
        });
    BatteryDaysService make() => BatteryDaysService(db, canMeasure: () => true);

    test('два дня, перезапуск продолжает последний', () async {
      final a = DateTime.now().subtract(const Duration(days: 1));
      final day1 = DateTime(a.year, a.month, a.day, 10);
      final day2 = day1.add(const Duration(days: 1));
      await put(_rest(day1, 10));
      await put(_rest(day2, 5));
      await make().tick();
      var l = await db.getBatteryDays();
      expect(l.map((d) => d.samples), [60, 30]);
      expect(l.every((d) => d.dirty), isTrue);
      await db.putBatteryDay(
          l[0].id, const BatteryDaysCompanion(dirty: Value(false)));
      await put(_rest(day2.add(const Duration(hours: 1)), 5));
      final s = make();
      await s.tick();
      l = await db.getBatteryDays();
      expect(l.map((d) => d.samples), [60, 60]);
      expect(l[0].dirty, isFalse, reason: 'законченный день не тронут');
      expect(s.days.length, 2);
    });
    test('остаток дня после чистки полный итог не заменяет', () async {
      final d = DateTime.now();
      final at = DateTime(d.year, d.month, d.day);
      await put(_rest(at, 10));
      await make().tick();
      await db.clearAllHalSamples();
      await put(_rest(at, 3));
      await make().tick();
      expect((await db.getBatteryDays()).single.samples, 60);
    });
    test('часы на минуту ушли в другой день: начатый день цел', () async {
      final n = DateTime.now();
      final today = DateTime(n.year, n.month, n.day, 0, 1);
      for (final other in [
        today.subtract(const Duration(days: 1)),
        today.add(const Duration(days: 1)),
      ]) {
        for (final restart in [false, true]) {
          await db.clearAllHalSamples();
          await db.delete(db.batteryDays).go();
          var s = make();
          await put(_rest(today, 100));
          await s.tick();
          await put(_rest(other, 2));
          await s.tick();
          await put(_rest(today.add(const Duration(minutes: 101)), 90));
          if (restart) s = make();
          await s.tick();
          final d = await db.getBatteryDay(batteryDayKey(today));
          // Первые 10 с после перевода часов назад — ещё не ясно, часы это
          // или запоздавшая строка: один отсчёт пропущен.
          expect(d!.samples, inInclusiveRange(1139, 1140),
              reason: '$other restart=$restart');
        }
      }
    });
    test('часы ошиблись на год: дни остаются, в счёт идут верные', () async {
      // Настоящий, с ушедшими вперёд часами, из облака с головы.
      final real = _day(1).copyWith(firstId: const Value(20));
      final ahead = _day(400).copyWith(firstId: const Value(10));
      final cloud = _day(500);
      List<String> counted(List<BatteryDay> d, DateTime now) => [
            for (final x in BatteryDaysService.countedDays(d, now)) x.day
          ];
      expect(counted([real, ahead, cloud], DateTime(2026, 12, 3)), [real.day]);
      // Часы отстали на год: настоящие дни не стёрты и вернутся в счёт.
      expect(counted([real], DateTime(2025, 12, 3)), isEmpty);
      expect(counted([real], DateTime(2026, 12, 3)), [real.day]);

      for (final d in [real, ahead, cloud]) {
        await db.into(db.batteryDays).insert(d.toCompanion(false));
      }
      final s = make();
      await put(_rest(DateTime.now().subtract(const Duration(minutes: 30)), 5));
      await s.tick();
      await s.tick();
      final left = [for (final d in await db.getBatteryDays()) d.day];
      expect(left, containsAll([real.day, ahead.day, cloud.day]));
    });
    test('день не сведён — замеры не стираются', () async {
      SharedPreferences.setMockInitialValues({'hal_retention_days': 3});
      final now = DateTime.now();
      await put(_rest(DateTime(now.year, now.month, now.day - 5, 12), 5));
      final m = DbMaintenance(db,
          canCompact: () => false,
          lastSampleBefore: now,
          beforeClean: BatteryDaysService(db, canMeasure: () => false).tick);
      expect(await m.setRetentionDays(3), 0);
    });
    test('дата 1970 года не записывается', () async {
      await put(_rest(DateTime(1970, 1, 2), 5));
      await make().tick();
      expect(await db.getBatteryDays(), isEmpty);
    });
    test('не голова — ничего не считается', () async {
      await put(_rest(DateTime.now(), 5));
      await BatteryDaysService(db, canMeasure: () => false).tick();
      expect(await db.getBatteryDays(), isEmpty);
    });
    test('чистка по сроку сначала сводит дни', () async {
      SharedPreferences.setMockInitialValues({'hal_retention_days': 3});
      final now = DateTime.now();
      final old = DateTime(now.year, now.month, now.day - 5, 12);
      await put(_rest(old, 5));
      await put([_s(now, 'speed', 0)]);
      final days = make();
      await DbMaintenance(db,
              canCompact: () => false,
              lastSampleBefore: now,
              beforeClean: days.tick)
          .setRetentionDays(3);
      expect(await db.halSignalsAfterId(0, const ['cell_v_lowest']), isEmpty);
      expect((await db.getBatteryDays()).single.samples, 30);
    });
    test('хранится не больше заданного числа дней', () async {
      for (var i = 0; i < 5; i++) {
        await db.putBatteryDay(null,
            _day(i).toCompanion(true).copyWith(id: const Value.absent()));
      }
      await db.trimBatteryDays(3);
      expect((await db.getBatteryDays()).map((d) => d.day),
          ['2026-12-03', '2026-12-04', '2026-12-05']);
    });
  });

  group('обмен днями', () {
    late AppDatabase db;
    late List<Map<String, dynamic>> sent, cloud;
    var refused = <String>[];
    BatteryDaySync make() => BatteryDaySync(db, post: (b) async {
          sent.addAll((b['items'] as List).cast<Map<String, dynamic>>());
          return {'received': 1, 'rejected_days': refused};
        }, pull: (since) async {
          final l =
              cloud.where((e) => (e['server_seq'] as int) > since).toList();
          return {
            'items': l,
            'next_since': l.isEmpty ? since : l.last['server_seq'],
            'has_more': false
          };
        });
    Future<void> add(BatteryDay d) => db.putBatteryDay(
        null, d.toCompanion(true).copyWith(id: const Value.absent()));
    // Настоящий ответ прода (SPRAVKA_drug2_battery_days_deployed.md).
    Map<String, dynamic> row(String day, int samples) => {
          'entity': 'battery_days',
          'server_seq': 83076,
          'client_uuid': null,
          'deleted_at': null,
          'data': {
            'id': 1,
            'device_id': 'ae118848',
            'day': day,
            'calc_version': 1,
            'samples': samples,
            'rest_samples': 10100,
            'rest_spread_mv': 6.5,
            'rest_spread_mid_mv': 5.5,
            'rest_spread_by_soc': [
              [0, null], [0, null], [0, null], [0, null], [5000, 5.5], //
              [4800, 6.0], [0, null], [0, null], [0, null], [0, null]
            ],
            'battery_temp_c': 11.5,
            'lowest_cells': {'17': 5200, '88': 310},
            'highest_cells': {'42': 4100},
            'cell_min_v': 3.21,
            'cell_max_v': 3.45,
            'insulation_mohm': 12.0,
            'insulation_min_mohm': 8.5,
            'insulation_samples': 600,
            'odometer_km': 13250.4,
            'server_seq': 83076,
          },
        };
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      sent = [];
      cloud = [];
      refused = [];
    });
    tearDown(() => db.close());

    test('до первого приёма ничего не уходит, потом все поля', () async {
      await add(_day(1));
      final s = make();
      await s.push();
      expect(sent, isEmpty);
      await s.pull();
      await s.push();
      expect(sent.single.keys.toSet(),
          (row('x', 1)['data'] as Map).keys.toSet()
            ..removeAll({'id', 'device_id', 'server_seq'}));
      expect(sent.single['lowest_cells'], {'133': 30, '129': 28, '85': 40});
      expect((await db.getBatteryDays()).single.dirty, isFalse);
      await s.push();
      expect(sent.length, 1);
    });
    test('день из облака: больший заменяет, меньший — нет', () async {
      await add(_day(1, samples: 700));
      cloud = [row('2026-12-02', 45000)];
      await make().pull();
      var d = (await db.getBatteryDays()).single;
      expect(d.samples, 45000);
      expect(d.dirty, isFalse);
      expect(d.bySoc[4], (5000, 5.5));
      expect(d.midSamples, 9800);
      expect(d.lowest, {17: 5200, 88: 310});
      await add(_day(2, samples: 700));
      cloud = [row('2026-12-03', 21)..['server_seq'] = 90000];
      await make().pull();
      d = (await db.getBatteryDays()).last;
      expect((d.samples, d.dirty), (700, true));
    });
    test('отвергнутый день не повторяется, новая привязка шлёт всё', () async {
      await add(_day(1));
      await add(_day(2));
      refused = ['2026-12-02'];
      final s = make();
      await s.pull();
      await s.push();
      expect((await db.getBatteryDays()).first.rejected, isTrue);
      expect(sent.length, 2);
      await s.push();
      expect(sent.length, 2);
      await s.reset(phone: false);
      await s.pull();
      await s.push();
      expect(sent.length, 4);
    });
    test('незаконченный день — не чаще раза в час', () async {
      await add(_day(1));
      final s = make();
      await s.pull();
      await s.push();
      final d = (await db.getBatteryDays()).single;
      await db.putBatteryDay(
          d.id,
          const BatteryDaysCompanion(
              samples: Value(800), dirty: Value(true)));
      await s.push();
      expect(sent.length, 1);
      await add(_day(2));
      await s.push();
      expect(sent.map((e) => e['day']), ['2026-12-02', '2026-12-02'],
          reason: 'день закончился — уходит сразу, новый ждёт');
    });
    test('изменившийся отвергнутый день предлагается снова', () async {
      final n = DateTime.now();
      final at = DateTime(n.year, n.month, n.day);
      Future<void> put(int from) => db.batch((b) => b.insertAll(db.halSamples, [
            for (final s in _rest(at.add(Duration(minutes: from)), 3))
              HalSamplesCompanion.insert(
                  timestamp: s.ts,
                  source: 'hal',
                  name: Value(s.name),
                  numericValue: Value(s.v))
          ]));
      final days = BatteryDaysService(db, canMeasure: () => true);
      await put(0);
      await days.tick();
      final d = (await db.getBatteryDays()).single;
      await db.putBatteryDay(d.id,
          const BatteryDaysCompanion(dirty: Value(false), rejected: Value(true)));
      await put(10);
      await days.tick();
      final e = (await db.getBatteryDays()).single;
      expect((e.dirty, e.rejected), (true, false));
    });
    test('испорченная строка обмен не останавливает', () async {
      cloud = [
        row('2026-12-02', 10)..['data']['rest_spread_mv'] = 'x',
        row('2026-12-03', 10),
      ];
      final s = make();
      await s.pull();
      expect((await db.getBatteryDays()).single.day, '2026-12-03');
    });
    test('телефон привязан к другой машине: чужие дни забыты', () async {
      cloud = [row('2026-12-02', 45000)];
      final s = make();
      await s.pull();
      await add(_day(3).copyWith(firstId: const Value(7)));
      await s.reset(phone: true);
      expect((await db.getBatteryDays()).single.firstId, 7);
    });
    test('строка вне пределов пачку не валит', () async {
      await add(_day(1).copyWith(cellMinV: const Value(3.9)));
      await add(_day(2));
      final s = make();
      await s.pull();
      await s.push();
      expect(sent.map((e) => e['day']), ['2026-12-03']);
    });
  });

  group('предупреждения', () {
    List<BatteryDay> days(int n, BatteryDay Function(int) f) =>
        [for (var i = 0; i < n; i++) f(i)];
    test('обычная батарея — тишина', () {
      expect(batteryAlerts(const []), isEmpty);
      expect(batteryAlerts(days(20, _day)), isEmpty);
    });
    test('изоляция: два дня подряд, не один и не из двух замеров', () {
      expect(
          batteryAlerts(days(10, (i) => _day(i, ins: i > 8 ? 8 : 17.4))),
          isEmpty);
      expect(
          batteryAlerts(days(
              10, (i) => _day(i, ins: i > 7 ? 8 : 17.4, insN: i > 7 ? 2 : 600))),
          isEmpty);
      final a = batteryAlerts(days(10, (i) => _day(i, ins: i > 7 ? 8 : 17.4)));
      expect(a.single.kind, BatteryAlertKind.insulation);
      expect(a.single.usual, 17.4);
    });
    test('разброс: больше 30 мВ, вдвое, три дня подряд', () {
      expect(batteryAlerts(days(12, (i) => _day(i, mid: i > 8 ? 30 : 7))),
          isEmpty, reason: 'до 30 мВ для LFP обычно');
      expect(batteryAlerts(days(12, (i) => _day(i, mid: i > 8 ? 34 : 18))),
          isEmpty, reason: 'меньше чем вдвое');
      expect(batteryAlerts(days(12, (i) => _day(i, mid: i > 9 ? 34 : 7))),
          isEmpty, reason: 'два дня');
      final a =
          batteryAlerts(days(12, (i) => _day(i, mid: i > 8 ? 34 : 7)));
      expect(a.single.kind, BatteryAlertKind.spread);
      expect((a.single.value, a.single.usual), (34, 7));
    });
    test('холод и новый способ расчёта с прошлым не сравниваются', () {
      expect(
          batteryAlerts(days(12,
              (i) => _day(i, mid: i > 8 ? 34 : 7, temp: i > 8 ? 2 : 20))),
          isEmpty);
      expect(
          batteryAlerts(days(12,
              (i) => _day(i, mid: i > 8 ? 34 : 7, temp: i > 8 ? -12 : 2))),
          isEmpty, reason: 'мороз с +2 °C не сравнивается');
      expect(
          batteryAlerts(days(
              12, (i) => _day(i, mid: i > 8 ? 34 : 7, ver: i > 8 ? 2 : 1))),
          isEmpty);
    });
    test('закрытая карточка забывается, когда отклонение прошло', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      Future<void> add(int i, double ins) => db.putBatteryDay(
          null,
          _day(i, ins: ins)
              .toCompanion(true)
              .copyWith(id: const Value.absent()));
      await add(1, 8);
      await add(2, 8);
      final s = BatteryDaysService(db, canMeasure: () => false);
      await s.reload();
      expect(s.openAlerts.length, 1);
      await s.hideAlert(BatteryAlertKind.insulation);
      await s.reload();
      expect((s.openAlerts.length, s.alerts.length), (0, 1));
      await add(3, 17);
      await s.reload();
      await add(4, 8);
      await add(5, 8);
      await s.reload();
      expect(s.openAlerts.length, 1);
      await db.close();
    });
  });

  group('цена скорости', () {
    AtlasSnapshotRow row(int band, int window, double kwh, int n) =>
        AtlasSnapshotRow(
          id: n,
          clientUuid: 'u$band$window$n',
          sessionUid: 's$n',
          source: 'hu',
          bandKmh: band,
          tempWindowC: window,
          kwh100: kwh,
          steadySeconds: 120,
          startedAt: _m(n * 600),
          frozenAt: _m(n * 600 + 5),
          updatedAt: _m(0),
        );
    final data = AtlasGridData.fromRows([
      for (var i = 0; i < 3; i++) ...[
        row(100, 15, 13.9, i),
        row(120, 15, 20.8, i + 10),
        row(100, 25, 15.2, i + 20),
        row(120, 25, 18.9, i + 30),
        row(100, -5, 17.5, i + 40),
      ],
      row(120, -5, 26, 50),
    ]);
    AtlasSpeedCost? at(double? t, [double? kwh = 43]) =>
        atlasSpeedCost(data, remainingKwh: kwh, tempC: t);
    test('одно окно, ближайшее, где записей хватает', () {
      expect(at(17), (slow: 100, fast: 120, km: 105, window: 15));
      expect(at(28)!.window, 25);
      expect(at(-3)!.window, 15, reason: 'на −5 у 120 одна запись');
    });
    test('нет остатка или температуры — строки нет', () {
      expect(at(17, null), isNull);
      expect(at(null), isNull);
    });
  });

  group('разбор поездки', () {
    ReasonTrip t(double km, double per100, {double? climate, int? bin}) => (
          km: km,
          kwh: km * per100 / 100,
          climateKwh: climate,
          speedHist: bin == null
              ? null
              : [for (var i = 0; i < 15; i++) i == bin ? 100 : 0],
        );
    final past = [for (var i = 0; i < 6; i++) t(20, 17, climate: 0.6, bin: 6)];
    const atlas = {60: 11.0, 70: 13.0, 110: 17.0, 120: 20.0};
    test('обычный, короткая, без прошлого', () {
      expect(tripReason(t(20, 18), past)!.percent, 0);
      expect(tripReason(t(4, 30), past), isNull);
      expect(tripReason(t(20, 30), [t(10, 17)]), isNull);
    });
    test('климат', () {
      final r = tripReason(t(20, 22, climate: 1.5), past)!;
      expect(r.causes, [TripCause.climate]);
      expect(r.percent, 29);
    });
    test('скорость, и климат в неё не входит', () {
      final r = tripReason(t(20, 24, climate: 0.4, bin: 11), past,
          atlas: atlas, climateKw: 1.5)!;
      expect(r.causes, [TripCause.speed]);
    });
    test('причина не найдена — только число', () {
      final r = tripReason(t(20, 26, climate: 0.7, bin: 6), past,
          atlas: atlas)!;
      expect(r.causes, isEmpty);
      expect(r.percent, 53);
    });
    test('причина в другую сторону не называется', () {
      expect(tripReason(t(20, 22, climate: 0.1), past)!.causes, isEmpty);
    });
  });

  group('паспорт', () {
    PassportSnapshot snap(DateTime ts, double km,
            {double soh = 96, double mv = 5, double temp = 10, double? kw}) =>
        (
          ts: ts,
          soc: 60,
          soh: soh,
          odometerKm: km,
          spreadMv: mv,
          tempC: temp,
          chargeKw: kw,
          inTrip: true,
        );
    Charge charge(int i, String kind,
            {bool hidden = false, String? owner, double s0 = 30}) =>
        Charge(
          id: i,
          clientUuid: 'c$i',
          startedAt: _m(i * 1440),
          endedAt: _m(i * 1440 + 600),
          timesExact: false,
          socStart: s0,
          socEnd: 96,
          energyKwh: 40,
          energySource: i.isEven ? 'bms' : 'soc',
          kind: kind,
          kindOwner: owner,
          dismissed: hidden,
          measuredDirty: false,
          ownerDirty: '',
          onServer: true,
        );
    BatteryPassport make({
      List<PassportSnapshot> snapshots = const [],
      List<Charge> charges = const [],
      List<BatteryDay> days = const [],
      String? model = 'bZ5',
    }) =>
        BatteryPassport.build(
          now: DateTime(2026, 12, 23),
          model: model,
          snapshots: snapshots,
          trips: const [],
          charges: charges,
          days: days,
          measured: const [],
        );
    test('пустая база: ни нулей, ни выводов', () {
      final p = make();
      expect(p.sohPct, isNull);
      expect(p.rest, isNull);
      expect(p.charges, isNull);
      expect(p.cycles, isNull);
      expect(p.weakCell, isNull);
      expect(p.spreadTrend, isNull);
    });
    test('чужой машине ёмкость не приписывается', () {
      final p = make(model: null, charges: [charge(1, 'ac')]);
      expect(p.spec, isNull);
      expect(p.cycles, isNull);
      expect(kBatterySpecs.keys.toSet(), kSupportedModels.toSet());
    });
    test('скрытое и исправленное владельцем видно числом', () {
      final c = make(charges: [
        charge(1, 'dc'),
        charge(2, 'dc', hidden: true),
        charge(3, 'dc', owner: 'ac'),
        charge(4, 'unknown', owner: 'ac', s0: 9),
        charge(5, 'ac', owner: 'ac'),
      ]).charges!;
      expect((c.count, c.hidden, c.kindByOwner), (4, 1, 2));
      expect((c.dc.count, c.ac.count, c.unknown.count), (1, 3, 0));
      expect((c.below20, c.below10, c.to95), (1, 1, 4));
    });
    test('SOH: один день на границе ступени не делает', () {
      final p = make(snapshots: [
        for (final (i, v) in const [
          (0, 92.0), (1, 92.0), (2, 91.0), (3, 92.0), (4, 91.0), (5, 91.0) //
        ])
          snap(_m(i * 1440), 1000.0 + i * 10, soh: v)
      ]);
      expect(p.sohSteps.map((s) => (s.soh, s.km)), [(92, 1000), (91, 1040)]);
    });
    test('слабая ячейка — только больше половины времени', () {
      expect(make(days: [_day(1), _day(2)]).weakCell, isNull);
      expect(
          make(days: [_day(1, lowest: '{"7":60,"9":30}')]).weakCell, 7);
    });
    test('старые дни в нынешнее состояние не входят', () {
      final p = make(days: [
        for (var i = 0; i < 20; i++) _day(i, ins: 5),
        for (var i = 90; i < 95; i++) _day(i, ins: 18),
      ]);
      expect((p.insulationMohm, p.insulationDays), (18, 5));
    });
    test('рост разброса — при одной температуре', () {
      List<PassportSnapshot> month(int m, double mv, double t) => [
            for (var i = 0; i < 40; i++)
              snap(DateTime(2026, m, 5, 10, i), m * 1000.0 + i,
                  mv: mv, temp: t)
          ];
      final p = make(snapshots: [
        ...month(5, 4, 10),
        ...month(9, 6, 10),
        ...month(11, 11, 2),
        ...month(12, 36, 10),
      ]);
      final t = p.spreadTrend!;
      expect((t.before, t.after, t.grew, t.group), (4, 36, true, 1));
      final same = make(snapshots: [
        ...month(5, 4, 20),
        ...month(9, 5, 20),
        ...month(12, 6, 20),
      ]).spreadTrend!;
      expect(same.grew, isFalse, reason: 'в полтора раза, но на 2 мВ');
    });
    test('файл собирается на обоих языках и на пустой базе', () async {
      ByteData font(String n) => ByteData.sublistView(
          File('assets/fonts/IBMPlexSans-$n.ttf').readAsBytesSync());
      final full = make(
          snapshots: [
            for (var i = 0; i < 400; i++)
              snap(DateTime(2026, 1, 1).add(Duration(days: i)),
                  1000.0 + i * 40,
                  soh: i < 200 ? 97 : 96, kw: i == 5 ? 93 : null)
          ],
          charges: [
            for (var i = 0; i < 9; i++)
              charge(i, i.isEven ? 'dc' : 'ac', hidden: i == 3)
          ],
          days: [for (var i = 0; i < 26; i++) _day(i)]);
      expect(full.months.length, 12);
      for (final p in [full, make(model: null)]) {
        for (final l in ['ru', 'en']) {
          final b = await renderBatteryPassport((
            data: p,
            locale: l,
            regular: font('Regular'),
            semiBold: font('SemiBold'),
          ));
          expect(String.fromCharCodes(b.take(5)), '%PDF-');
          expect(b.length, greaterThan(10000));
        }
      }
    });
  });
}
