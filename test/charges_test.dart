// v0.2.53+252 — журнал зарядок: вывод из показаний, стоимость, обмен с
// облаком; лимит аккаунта; названия неисправностей. База в памяти.
@Timeout(Duration(seconds: 60))
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/car_issues.dart';
import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/data/uuid_v5.dart';
import 'package:bz5_companion/l10n/strings.dart';
import 'package:bz5_companion/services/car_status_service.dart';
import 'package:bz5_companion/services/charge_cost.dart';
import 'package:bz5_companion/services/charge_deriver.dart';
import 'package:bz5_companion/services/charge_journal.dart';
import 'package:bz5_companion/services/charge_sync.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart'
    show AccountLimit;
import 'package:bz5_companion/services/cost_settings.dart';

final _t0 = DateTime(2026, 12, 20, 22);
DateTime _m(num minutes) =>
    _t0.add(Duration(seconds: (minutes * 60).round()));

ChargeTrip _tr(int id, num from, num? to, {double? s0, double? s1}) => (
      id: id,
      uuid: '0000000$id-0000-7000-8000-000000000000',
      startedAt: _m(from),
      endedAt: to == null ? null : _m(to),
      startSoc: s0,
      endSoc: s1,
      endOdometerKm: 100.0 + id,
    );

/// Кадры: (минута, кВт·ч, поездка).
List<EnergyFrame> _fr(List<(num, double, int?)> l) => [
      for (final (i, (m, v, t)) in l.indexed)
        (id: i + 1, ts: _m(m), kwh: v, tripId: t)
    ];

void main() {
  late DebugPrintCallback was;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    was = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) {};
  });
  tearDown(() => debugPrint = was);

  test('uuidV5 — пример из RFC и нижний регистр', () {
    expect(uuidV5('6ba7b810-9dad-11d1-80b4-00c04fd430c8', 'www.example.com'),
        '2ed6657d-e927-568b-95e1-2665a8aea6a2');
    expect(chargeUuid('ABCD'), chargeUuid('abcd'));
  });

  group('зарядки по остатку', () {
    final trips = [_tr(1, -60, 0), _tr(2, 800, 830)];

    test('голова спала: разница до и после сна, время границами', () {
      final r = findEnergyRises(
          _fr([(-1, 31.4, 1), (1, 31.3, 1), (780, 65.2, null), (781, 65.2, null)]),
          trips);
      expect(r, hasLength(1));
      expect(r.single.trip.id, 1);
      expect(r.single.kwh, closeTo(33.9, 1e-9));
      expect(r.single.exact, isFalse);
      expect(r.single.startedAt, _m(1));
      expect(r.single.endedAt, _m(780));
    });
    test('первый кадр пришёл уже в движении', () {
      final r = findEnergyRises(
          _fr([(-1, 31.3, 1), (801, 65.2, 2), (802, 65.0, 2)]), trips);
      expect(r.single.kwh, closeTo(33.9, 1e-9));
      expect(r.single.trip.id, 1);
    });
    test('один новый кадр ещё не зарядка', () {
      expect(
          findEnergyRises(
              _fr([(-1, 31.4, 1), (1, 31.3, 1), (780, 65.2, null)]), trips),
          isEmpty);
    });
    test('приложение работало: время точное', () {
      final r = findEnergyRises(
          _fr([
            (-1, 10, 1),
            for (var i = 0; i < 20; i++) (1 + i * .5, 10 + i * .5, null),
            (12, 19.5, null)
          ]),
          trips);
      expect(r.single.exact, isTrue);
      expect(r.single.kwh, closeTo(9.5, 1e-9));
      expect(r.single.endedAt, _m(10.5));
    });
    test('несколько подъёмов одной стоянки — одна запись', () {
      final r = findEnergyRises(
          _fr([
            (-1, 20, 1), (5, 20, null), (100, 25, null), (101, 25, null), //
            (200, 24, null), (201, 24, null), (300, 27, null), (301, 27, null)
          ]),
          trips);
      expect(r.single.kwh, closeTo(8, 1e-9));
      expect(r.single.endedAt, _m(300));
    });
    test('старый кадр после пробуждения, мусор и мелочь — не зарядка', () {
      final r = findEnergyRises(
          _fr([
            (-1, 25.9, 1), (1, 25.9, null), (1.5, 26.9, null), //
            (2, 25.9, null), (3, 242.2, null), (4, 25.9, null), //
            (500, 26.8, null), (501, 26.8, null)
          ]),
          trips);
      expect(r, isEmpty);
    });
    test('кабель вставлен до закрытия поездки: первые минуты не теряются', () {
      final r = findEnergyRises(
          _fr([
            (-20, 21, 1), (-9, 20, 1), (-6, 20.3, 1), (-1, 20.8, 1), //
            (2, 21.1, null), (5, 21.4, null), (9, 22, null), (10, 22, null)
          ]),
          trips);
      expect(r.single.kwh, closeTo(2, 1e-9));
      expect(r.single.startedAt, _m(-9));
    });
    test('одна стоянка — не меньше половины короткого интервала', () {
      expect(sameStop(_m(0), _m(100), _m(90), _m(300)), isFalse);
      expect(sameStop(_m(0), _m(100), _m(40), _m(300)), isTrue);
      expect(sameStop(_m(0), _m(100), _m(50), _m(50)), isTrue);
      expect(sameStop(_m(0), _m(100), _m(101), _m(300)), isFalse);
    });
    test('рекуперация в поездке — не зарядка', () {
      expect(
          findEnergyRises(
              _fr([(-30, 20, 1), (-20, 20.8, 1), (-10, 21.5, 1), (-9, 21.5, 1)]),
              trips),
          isEmpty);
    });
    test('часы после пробуждения отстали: конец не раньше начала', () {
      final r = findEnergyRises(
          _fr([(1, 3.8, 1), (-50, 13.2, null), (780, 65.2, null), (781, 65.2, null)]),
          trips);
      expect(r.single.kwh, closeTo(61.4, 1e-9));
      expect(r.single.endedAt.isBefore(r.single.startedAt), isFalse);
    });
    test('до первой поездки ключа нет — нет и записи', () {
      expect(
          findEnergyRises(_fr([(1, 10, null), (2, 40, null), (3, 40, null)]),
              [_tr(5, 10, 20)]),
          isEmpty);
    });
  });

  test('старые зарядки по SOC: порог и перепутанное время', () {
    final r = findSocRises([
      _tr(1, 0, 10, s0: 60, s1: 50),
      _tr(2, 100, 110, s0: 80, s1: 70), // +30 — зарядка
      _tr(3, 200, 210, s0: 72, s1: 60), // +2 — отдых батареи
      _tr(4, 205, 220, s0: 90, s1: 80), // раньше конца предыдущей
      _tr(5, 300, null, s0: 84, s1: null), // +4
      _tr(6, 400, 410, s0: 99, s1: 90), // конца у прошлой нет
    ]);
    expect(r.map((x) => x.trip.id), [1, 4]);
    expect(r.first.kwh, closeTo(30 * kPackKwh / 100, 1e-9));
  });

  test('вид и пиковая мощность', () {
    expect(chargeKind([8, 9, 8]), 'ac');
    expect(chargeKind([11, 11, 9]), 'dc');
    expect(chargeKind([8]), 'unknown');
    expect(
        chargePeakKw([
          (name: 'pack_current', v: -200), // напряжения ещё нет
          (name: 'pack_voltage', v: 450),
          (name: 'pack_current', v: 300), // разряд
          (name: 'pack_current', v: -100),
          (name: 'pack_current', v: -60),
        ]),
        45);
  });

  // ── журнал ──

  Future<int> trip(AppDatabase db, num from, num to, String uuid,
          {double? s0, double? s1}) =>
      db.into(db.trips).insert(TripsCompanion.insert(
          startedAt: _m(from),
          endedAt: Value(_m(to)),
          startSoc: Value(s0),
          endSoc: Value(s1),
          endOdometer: const Value(13813),
          clientUuid: Value(uuid)));
  Future<void> sig(AppDatabase db, num m, String name, double v, [int? t]) =>
      db.into(db.halSamples).insert(HalSamplesCompanion.insert(
          timestamp: _m(m),
          source: 'hal',
          name: Value(name),
          numericValue: Value(v),
          tripId: Value(t)));
  const en = 'gb_remaining_energy_kwh';

  Future<AppDatabase> night() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final a = await trip(db, -200, -100, 'u-a', s0: 60, s1: 40);
    final b = await trip(db, -60, 0, 'u-b', s0: 58, s1: 51);
    expect((a, b), (1, 2));
    await sig(db, -1, en, 31.4, b);
    await sig(db, -1, 'soc_precise', 50.8, b);
    await sig(db, 1, en, 31.3, b);
    await sig(db, 1.2, 'fh_charging_type', 9);
    await sig(db, 780, en, 65.2);
    await sig(db, 780, 'soc_precise', 98.9);
    return db;
  }

  group('журнал', () {
    test('поездки появились после первого прохода — старые добираются',
        () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final j = ChargeJournal(db, canMeasure: () => true);
      await j.tick();
      expect(j.all, isEmpty);
      await trip(db, -200, -100, 'u-a', s0: 60, s1: 40);
      await trip(db, -60, 0, 'u-b', s0: 58, s1: 51);
      await j.tick();
      expect(j.all, hasLength(1));
      await db.close();
    });

    test('ночная зарядка, старая по SOC, повторный запуск без дублей',
        () async {
      final db = await night();
      final j = ChargeJournal(db, canMeasure: () => true);
      await j.tick();
      // Второго кадра ещё нет: есть только старая, между поездками 1 и 2.
      expect(j.all.map((c) => c.energySource), ['soc']);
      expect(j.all.single.clientUuid, chargeUuid('u-a'));
      await sig(db, 780.5, en, 65.2);
      await j.tick();
      expect(j.all, hasLength(2));
      final c = j.all.first;
      expect(c.clientUuid, chargeUuid('u-b'));
      expect(c.energyKwh, closeTo(33.9, 1e-9));
      expect((c.socStart, c.socEnd), (50.8, 98.9));
      expect(c.kind, 'ac');
      expect(c.timesExact, isFalse);
      expect(c.peakKw, isNull);
      expect(c.odometerKm, 13813);
      expect(c.measuredDirty, isTrue);

      final j2 = ChargeJournal(db, canMeasure: () => true);
      await j2.tick();
      await j2.reload();
      expect(j2.all, hasLength(2));
      await db.close();
    });

    test('уточнение растит запись и не трогает поля владельца', () async {
      final db = await night();
      await sig(db, 780.5, en, 65.2);
      final j = ChargeJournal(db, canMeasure: () => true);
      await j.tick();
      final c = j.all.first;
      await j.edit(c,
          pricePerKwh: const Value(0.5), currency: const Value('Br'));
      await db.updateCharge(
          c.id,
          const ChargesCompanion(
              measuredDirty: Value(false), onServer: Value(true)));
      await sig(db, 800, en, 67.0);
      await sig(db, 800.5, en, 67.0);
      await j.tick();
      final d = j.all.first;
      expect(d.id, c.id);
      expect(d.energyKwh, closeTo(35.7, 1e-9));
      expect(d.pricePerKwh, 0.5);
      expect(d.ownerDirty, 'currency,price_per_kwh');
      expect(d.measuredDirty, isTrue);
      await db.close();
    });

    test('часть кадров вычищена — запись не уменьшается', () async {
      final db = await night();
      await sig(db, 780.5, en, 65.2);
      await ChargeJournal(db, canMeasure: () => true).tick();
      await db.customStatement(
          "UPDATE hal_samples SET numeric_value = 60 WHERE numeric_value < 32 AND name = '$en'");
      final j = ChargeJournal(db, canMeasure: () => true);
      await j.tick();
      await j.reload();
      expect(j.all.first.energyKwh, closeTo(33.9, 1e-9));
      await db.close();
    });

    test('измерять нельзя — ничего не пишет', () async {
      final db = await night();
      await sig(db, 780.5, en, 65.2);
      await ChargeJournal(db, canMeasure: () => false).tick();
      expect(await db.getCharges(), isEmpty);
      await db.close();
    });
  });

  // ── стоимость ──

  Charge ch(
          {int id = 1,
          num from = 0,
          num to = 60,
          double s0 = 50,
          double s1 = 80,
          double kwh = 20,
          double? price,
          String? cur,
          double? billed,
          bool dismissed = false,
          bool onServer = false,
          bool dirty = true,
          String owner = '',
          String source = 'bms',
          String? place}) =>
      Charge(
          id: id,
          clientUuid: 'c$id',
          startedAt: _m(from),
          endedAt: _m(to),
          timesExact: false,
          socStart: s0,
          socEnd: s1,
          energyKwh: kwh,
          energySource: source,
          kind: 'ac',
          pricePerKwh: price,
          currency: cur,
          billedKwh: billed,
          place: place,
          dismissed: dismissed,
          measuredDirty: dirty,
          ownerDirty: owner,
          onServer: onServer);

  group('стоимость', () {
    double home(DateTime t) => 0.3;
    double? tariff(Charge c) => 0.3;
    test('по счётчику, своя цена, потери', () {
      expect(chargeCost(ch(), tariff), closeTo(6, 1e-9));
      expect(chargeCost(ch(price: 0, cur: 'Br'), tariff), 0);
      final c = ch(price: 0.5, cur: 'Br', billed: 25);
      expect(chargeCost(c, tariff), 12.5);
      expect(chargeLoss(c)!.kwh, 5);
      expect(chargeLoss(c)!.pct, 20);
      expect(chargeLoss(ch()), isNull);
      expect(chargeLoss(ch(billed: 10)), isNull);
      expect(chargeCost(ch(), (_) => null), isNull);
    });
    test('бесплатный остаток — ноль, а не неизвестная цена', () {
      final half = kPackKwh / 2;
      final b = BatteryPrice([
        ch(s0: 0, kwh: half, price: 0, cur: 'Br'),
        ch(id: 2, from: 100, to: 160, s0: 50, kwh: half, price: 0.8, cur: 'Br')
      ], (_) => 0, (_) => null, 'Br');
      expect(b.at(_m(200)), closeTo(0.4, 1e-9));
    });
    test('цена энергии усредняется по батарее', () {
      final half = kPackKwh / 2;
      final b = BatteryPrice(
          [ch(s0: 50, kwh: half, price: 0.9, cur: 'Br')], home, tariff, 'Br');
      expect(b.at(_m(-1)), 0.3);
      // Поездка началась раньше первого кадра после сна — уже новая цена.
      expect(b.at(_m(59)), closeTo(0.6, 1e-9));
      expect(b.at(_m(61)), closeTo(0.6, 1e-9));
    });
    test('счётчик поднимает цену энергии, чужая валюта пропускается', () {
      final b = BatteryPrice(
          [ch(s0: 0, kwh: 20, price: 0.4, cur: 'Br', billed: 25)], home, tariff, 'Br');
      expect(b.at(_m(61)), closeTo(0.5, 1e-9));
      final e = BatteryPrice(
          [ch(s0: 0, kwh: 20, price: 0.4, cur: '€')], home, tariff, 'Br');
      expect(e.at(_m(61)), 0.3);
    });
    test('настройки: тарифы и цена поездки', () async {
      SharedPreferences.setMockInitialValues(
          {'cost_per_kwh': 0.3, 'currency_symbol': 'Br'});
      final c = CostSettings();
      await c.load();
      final prices = CostSettings.withPrice(const [], 0.1, null);
      await c.setTariffs([
        (name: ' Ночь ', kind: null, prices: prices),
        (name: '', kind: null, prices: prices)
      ]);
      final d = CostSettings();
      await d.load();
      expect(d.tariffs.map((t) => (t.name, t.kind, t.price)),
          [('Ночь', null, 0.1)]);
      expect(d.priceAt(_m(61)), 0.3);
      d.setCharges([ch(s0: 0, price: 0.9, cur: 'Br')]);
      expect(d.priceAt(_m(61)), closeTo(0.9, 1e-9));
      expect(d.homePriceAt(_m(61)), 0.3);
      expect(CostSettings.formatIn(10.848, 'Br', cents: true), '10.85 Br');
      expect(CostSettings.formatIn(12.34, '€'), '€12.3');
    });
  });

  // ── обмен ──

  Map<String, dynamic> server(String uuid,
          {double kwh = 27,
          String source = 'bms',
          double? price,
          num from = 1,
          num to = 780,
          int seq = 10}) =>
      {
        'entity': 'charges',
        'server_seq': seq,
        'client_uuid': uuid,
        'deleted_at': null,
        'data': {
          'client_uuid': uuid,
          'started_at': _m(from).toUtc().toIso8601String(),
          'ended_at': _m(to).toUtc().toIso8601String(),
          'times_exact': false,
          'soc_start': 58.0,
          'soc_end': 99.0,
          'energy_kwh': kwh,
          'energy_source': source,
          'kind': 'ac',
          'peak_kw': null,
          'odometer_km': 13250.4,
          'kind_owner': null,
          'price_per_kwh': price,
          'currency': price == null ? null : 'Br',
          'billed_kwh': null,
          'place': null,
          'dismissed': false,
        },
      };

  group('обмен', () {
    late AppDatabase db;
    late List<Map<String, dynamic>> sent;
    late List<Map<String, dynamic>> cloud;
    late List<int> asked;
    var unknown = <String>[];
    ChargeSync make() => ChargeSync(db, post: (b) async {
          sent.addAll((b['items'] as List).cast<Map<String, dynamic>>());
          return {'unknown': unknown};
        }, pull: (since) async {
          asked.add(since);
          final l =
              cloud.where((e) => (e['server_seq'] as int) > since).toList();
          return {
            'items': l,
            'next_since': l.isEmpty ? since : l.last['server_seq'],
            'has_more': false
          };
        });
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      sent = [];
      cloud = [];
      asked = [];
      unknown = [];
    });
    tearDown(() => db.close());
    Future<void> add(Charge c) =>
        db.insertCharge(c.toCompanion(true).copyWith(id: const Value.absent()));

    test('до первого приёма ничего не уходит, потом запись целиком', () async {
      await add(ch(price: 0.4, cur: 'Br', owner: 'currency,price_per_kwh'));
      final s = make();
      await s.push(headUnit: true);
      expect(sent, isEmpty);
      await s.pull(headUnit: true);
      await s.push(headUnit: true);
      expect(sent.single['energy_kwh'], 20);
      expect(sent.single.containsKey('peak_kw'), isTrue);
      expect(sent.single['price_per_kwh'], 0.4);
      expect('${sent.single['started_at']}', endsWith('Z'));
      final c = (await db.getCharges()).single;
      expect((c.onServer, c.measuredDirty, c.ownerDirty), (true, false, ''));
      await s.push(headUnit: true);
      expect(sent, hasLength(1));
    });

    test('телефон шлёт только правку и только известной записи', () async {
      await add(ch(onServer: true, dirty: false, owner: 'place', place: 'Дача'));
      await add(ch(id: 2, from: 100, to: 160, owner: 'place', place: 'x'));
      final s = make();
      await s.pull(headUnit: false);
      await s.push(headUnit: false);
      expect(sent, [
        {'client_uuid': 'c1', 'place': 'Дача'}
      ]);
    });

    test('неизвестная серверу: правка остаётся до выгрузки головой', () async {
      await add(ch(onServer: true, dirty: false, owner: 'place', place: 'x'));
      unknown = ['c1'];
      final s = make();
      await s.pull(headUnit: false);
      await s.push(headUnit: false);
      final c = (await db.getCharges()).single;
      expect((c.onServer, c.ownerDirty), (false, 'place'));
      await s.push(headUnit: false);
      expect(sent, hasLength(1));
    });

    test('приём: новая запись, свои правки целы, курсор едет', () async {
      cloud = [server('c1', price: 0.25)];
      final s = make();
      var applied = 0;
      s.onApplied = () => applied++;
      await s.pull(headUnit: false);
      var c = (await db.getCharges()).single;
      expect((c.pricePerKwh, c.energyKwh, c.onServer), (0.25, 27, true));
      expect(applied, 1);
      await db.updateCharge(
          c.id,
          const ChargesCompanion(
              pricePerKwh: Value(0.9), ownerDirty: Value('price_per_kwh')));
      cloud = [server('c1', price: 0.1, kwh: 30, seq: 11)];
      final s2 = make();
      await s2.pull(headUnit: false);
      c = (await db.getCharges()).single;
      expect((c.pricePerKwh, c.energyKwh), (0.9, 30));
      expect(asked, [0, 10]);
      // Чаще раза в пять минут не спрашивает.
      await s2.pull(headUnit: false);
      expect(asked, hasLength(2));
    });

    test('голова: своё неотправленное измерение вернее облачного', () async {
      await add(ch(from: 1, to: 780, kwh: 33.9));
      cloud = [server('c1', kwh: 5, price: 0.25)];
      final s = make();
      await s.pull(headUnit: true);
      var c = (await db.getCharges()).single;
      expect((c.energyKwh, c.pricePerKwh, c.measuredDirty), (33.9, 0.25, true));
      await s.push(headUnit: true);
      expect(sent.single['energy_kwh'], 33.9);
      expect(sent.single.containsKey('price_per_kwh'), isFalse);
      // …но оценка по SOC уступает остатку батареи.
      await db.updateCharge(
          c.id,
          const ChargesCompanion(
              energySource: Value('soc'), measuredDirty: Value(true)));
      cloud = [server('c1', kwh: 31, seq: 12)];
      await make().pull(headUnit: true);
      c = (await db.getCharges()).single;
      expect((c.energyKwh, c.energySource), (31, 'bms'));
    });

    test('та же стоянка под другим ключом не даёт второй записи', () async {
      await add(ch(from: 1, to: 780, kwh: 33.9, source: 'soc'));
      cloud = [server('other')];
      await make().pull(headUnit: true);
      final c = (await db.getCharges()).single;
      expect((c.clientUuid, c.energyKwh), ('other', 27));
    });

    test('строка вне пределов сервера не держит остальные', () async {
      await add(ch(s0: 80, s1: 80.004));
      await add(ch(id: 2, from: 100, to: 160, price: 200000, cur: 'Br'));
      await add(ch(id: 3, from: 200, to: 260));
      final s = make();
      await s.pull(headUnit: true);
      await s.push(headUnit: true);
      expect(sent.map((e) => e['client_uuid']), ['c3']);
    });

    test('правка во время отправки не теряется', () async {
      await add(ch(onServer: true, dirty: false, owner: 'place', place: 'a'));
      final s = ChargeSync(db, post: (b) async {
        final c = (await db.getCharges()).single;
        await db.updateCharge(
            c.id, const ChargesCompanion(place: Value('b')));
        return {'unknown': <String>[]};
      }, pull: (since) async => {'items': [], 'next_since': 0});
      await s.pull(headUnit: false);
      await s.push(headUnit: false);
      expect((await db.getCharges()).single.ownerDirty, 'place');
    });

    test('другая запись в облаке: всё спрашивается и шлётся заново', () async {
      await add(ch(onServer: true, dirty: false));
      final s = make();
      await s.pull(headUnit: true);
      await s.push(headUnit: true);
      expect(sent, isEmpty);
      await s.reset();
      await s.push(headUnit: true);
      expect(sent, isEmpty); // сначала приём
      await s.pull(headUnit: true);
      await s.push(headUnit: true);
      expect(sent, hasLength(1));
      expect(asked, [0, 0]);
    });
  });

  test('лимит аккаунта: разбор ответа', () {
    const body = '{"detail":{"error":{"code":"account_limit","limit":'
        '"daily_rows","max":3000,"resets_at":"2026-12-23T00:00:00Z"}}}';
    final l = AccountLimit.parse(body, '19800')!;
    expect((l.name, l.max, l.wait), ('daily_rows', 3000, const Duration(seconds: 19800)));
    expect(l.resetsAt!.isUtc, isFalse);
    expect(AccountLimit.parse(body, null)!.wait, const Duration(hours: 1));
    expect(AccountLimit.parse('{"detail":{"error":{"code":"rate_limited"}}}', '5'),
        isNull);
    expect(AccountLimit.parse('не json', '5'), isNull);
  });

  group('неисправности по таблице', () {
    CarStatus st(String raw, int n,
            {Set<String> known = const {}, bool bz5 = true}) =>
        CarStatus(
            available: true,
            issueNum: n,
            issueRaw: raw,
            issues: CarIssue.parse(raw),
            knownIds: known,
            tableApplies: bz5);
    String ids(List<int> l) => '[${l.map((i) => '{"mIssueId":$i}').join(',')}]';

    test('номера 18 и 20, короткое название без совета', () {
      final before = S.locale;
      S.locale = 'ru';
      expect(carIssueInfo('18', tableApplies: true).name, contains('PCS'));
      expect(carIssueInfo('20', tableApplies: true).name,
          contains('выходе из полосы'));
      expect(carIssueShort('22', tableApplies: true),
          'Неисправность датчика батареи 12 В');
      expect(carIssueShort('77', tableApplies: true), 'Код 77');
      expect(carIssueShort('18', tableApplies: false), 'Код 18');
      S.locale = before;
    });
    test('сообщения — не неисправности', () {
      final s = st(ids([43, 6]), 2);
      expect(s.isHealthy, isTrue);
      expect(s.faultCount, 0);
      expect(s.notices, hasLength(2));
      // На BZ3 таблицы нет: любой номер — неисправность.
      expect(st(ids([43, 6]), 2, bz5: false).faultCount, 2);
      // Неизвестный номер — тоже.
      expect(st(ids([99]), 1).faultCount, 1);
    });
    test('опасную отметить известной нельзя', () {
      expect(st(ids([18, 20]), 2, known: {'18', '20'}).allIssuesKnown, isTrue);
      final s = st(ids([18, 14]), 2, known: {'18', '14'});
      expect(s.allIssuesKnown, isFalse);
      expect(s.newFaults.map((i) => i.id), ['14']);
    });
    test('список не разобрался или короче счётчика', () {
      expect(st('мусор', 2).faultCount, 2);
      expect(st(ids([43]), 2).faultCount, 1);
      expect(st(ids([43]), 2).isHealthy, isFalse);
      expect(const CarStatus(available: true).hasHealthSignal, isFalse);
    });
  });
}
