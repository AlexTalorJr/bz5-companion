// v0.2.58+257 — тариф для быстрых, копия тарифа в облаке, вид зарядки с
// ненадёжным началом, разброс поездки. База в памяти.
@Timeout(Duration(seconds: 60))
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/cell_spread_norm.dart';
import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/services/charge_deriver.dart';
import 'package:bz5_companion/services/charge_journal.dart';
import 'package:bz5_companion/services/cost_settings.dart';
import 'package:bz5_companion/services/tariff_sync.dart';

final _day = DateTime(2026, 12, 20);

Charge _charge(String kind,
        {String? owner, double? price, DateTime? at, double s0 = 0}) =>
    Charge(
        id: 1,
        clientUuid: 'c',
        startedAt: at ?? _day,
        endedAt: (at ?? _day).add(const Duration(hours: 1)),
        timesExact: false,
        socStart: s0,
        socEnd: 80,
        energyKwh: 20,
        energySource: 'bms',
        kind: kind,
        kindOwner: owner,
        pricePerKwh: price,
        currency: price == null ? null : 'Br',
        dismissed: false,
        measuredDirty: false,
        ownerDirty: '',
        onServer: true);

/// Сервер §4.6: одна запись, номер, 409 на чужой номер.
class _Server {
  Map<String, dynamic>? row;
  String? fail;
  final List<Map<String, dynamic>> puts = [];
  int gets = 0;

  /// Выполнить между чтением и отправкой.
  Future<void> Function()? between;
  Future<void> Function()? duringPut;

  Future<({Map<String, dynamic> body, String? error})> call(
      String method, String path,
      {Map<String, Object?>? json}) async {
    expect(path, '/v2/tariff');
    if (fail != null) return (body: const <String, dynamic>{}, error: fail);
    if (method == 'GET') {
      gets++;
      final body = jsonDecode(jsonEncode({'tariff': row}));
      await between?.call();
      return (body: body as Map<String, dynamic>, error: null);
    }
    final j = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
    puts.add(j);
    await duringPut?.call();
    if (j['rev'] != row?['rev']) {
      return (body: const <String, dynamic>{}, error: 'stale_rev');
    }
    row = {...j, 'rev': (row?['rev'] as int? ?? 0) + 1, 'updated_at': 'x'};
    return (
      body: jsonDecode(jsonEncode({'tariff': row})) as Map<String, dynamic>,
      error: null
    );
  }
}

Future<CostSettings> _load(Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  final c = CostSettings();
  await c.load();
  return c;
}

/// Настройки владельца из экспорта 25.12.
const _owner = <String, Object>{
  'cost_per_kwh': 0.32,
  'currency_symbol': 'Br',
  'tariffs': '[["Быстрая станция",0.73]]',
};

Map<String, dynamic> _row(int rev,
        {double home = 0.5, List<Object> tariffs = const []}) =>
    {
      'rev': rev,
      'currency': 'Br',
      'home': [
        {'from': null, 'price': home}
      ],
      'tariffs': tariffs,
    };

void main() {
  late DebugPrintCallback was;
  setUp(() {
    was = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) {};
  });
  tearDown(() => debugPrint = was);

  group('тариф для быстрых', () {
    test('настройки до +257: «Быстрая станция» узнана, цена на все даты',
        () async {
      final c = await _load(_owner);
      expect(c.fastTariff!.name, 'Быстрая станция');
      expect(c.tariffFor(_charge('dc', at: DateTime(2026, 7, 3))), 0.73);
      expect(c.tariffFor(_charge('ac')), 0.32);
      expect(c.tariffFor(_charge('unknown')), 0.32);
      // Вид с поправкой владельца.
      expect(c.tariffFor(_charge('unknown', owner: 'dc')), 0.73);
      expect(c.tariffFor(_charge('dc', owner: 'ac')), 0.32);
      expect(c.unsent, isEmpty);
    });
    test('название на другом языке и чужое название', () async {
      expect((await _load({'tariffs': '[["Fast charger",1]]'})).fastTariff,
          isNotNull);
      final c = await _load(
          {'cost_per_kwh': 0.32, 'tariffs': '[["У дороги",1]]'});
      expect(c.fastTariff, isNull);
      expect(c.tariffFor(_charge('dc')), 0.32);
    });
    test('цены нет ни у кого — неизвестна, ноль у станции — бесплатно',
        () async {
      expect((await _load({})).tariffFor(_charge('dc')), isNull);
      final c = await _load({'tariffs': '[["Быстрая станция",0]]'});
      expect(c.tariffFor(_charge('dc')), 0);
    });
    test('новая цена с сегодняшнего дня прошлых зарядок не меняет', () async {
      final c = await _load(_owner);
      final t = c.fastTariff!;
      await c.setTariffs([
        (
          name: t.name,
          kind: t.kind,
          prices: CostSettings.withPrice(t.prices, 0.9, _day)
        )
      ]);
      final d = CostSettings();
      await d.load();
      expect(d.tariffFor(_charge('dc', at: DateTime(2026, 12, 19))), 0.73);
      expect(d.tariffFor(_charge('dc', at: _day)), 0.9);
      expect(d.unsent, {'tariffs'});
    });
    test('поездка после быстрой зарядки едет по её цене', () async {
      final c = await _load(_owner);
      c.setCharges([_charge('dc')]);
      expect(c.priceAt(_day.add(const Duration(hours: 5))),
          closeTo(0.73, 1e-9));
      expect(c.priceAt(_day.subtract(const Duration(hours: 5))), 0.32);
    });
  });

  group('копия в облаке', () {
    late _Server server;
    setUp(() => server = _Server());
    TariffSync make(CostSettings c) => TariffSync(server.call)..settings = c;
    Future<int?> rev() async =>
        (await SharedPreferences.getInstance()).getInt(TariffSync.revKey);

    test('записи нет: голова создаёт, повтор ничего не шлёт', () async {
      final c = await _load(_owner);
      final s = make(c);
      await s.sync(headUnit: true, phoneAlone: false);
      expect(server.puts, hasLength(1));
      expect(server.puts.single, {
        'rev': null,
        'currency': 'Br',
        'home': [
          {'from': null, 'price': 0.32}
        ],
        'tariffs': [
          {
            'name': 'Быстрая станция',
            'kind': 'dc',
            'prices': [
              {'from': null, 'price': 0.73}
            ]
          }
        ],
      });
      expect(await rev(), 1);
      await s.sync(headUnit: true, phoneAlone: false);
      expect(server.gets, 1, reason: 'раз в пять минут');
      await make(c).sync(headUnit: true, phoneAlone: false);
      expect(server.puts, hasLength(1));
    });
    test('записи нет: телефон ждёт голову, без головы создаёт сам', () async {
      final c = await _load(_owner);
      await make(c).sync(headUnit: false, phoneAlone: false);
      expect(server.puts, isEmpty);
      await make(c).sync(headUnit: false, phoneAlone: true);
      expect(server.puts, hasLength(1));
    });
    test('правка на телефоне, пока записи нет, уходит сразу', () async {
      final c = await _load(_owner);
      final s = make(c);
      await s.sync(headUnit: false, phoneAlone: false);
      await c.setCost(0.4);
      await s.sync(headUnit: false, phoneAlone: false);
      expect(server.row!['home'], [
        {'from': null, 'price': 0.4}
      ]);
      expect(c.unsent, isEmpty);
    });
    test('запись есть, правок нет: действует она', () async {
      server.row = _row(7);
      final c = await _load(_owner);
      await make(c).sync(headUnit: false, phoneAlone: false);
      expect(c.costPerKwh, 0.5);
      expect(c.tariffs, isEmpty);
      expect(server.puts, isEmpty);
      final d = CostSettings();
      await d.load();
      expect(d.costPerKwh, 0.5, reason: 'записано на устройство');
      expect(d.unsent, isEmpty);
    });
    test('правка переносится поверх чужой записи одной частью', () async {
      server.row = _row(7, tariffs: [
        {'name': 'Ночь', 'kind': null, 'prices': <Object>[]}
      ]);
      final c = await _load({..._owner, TariffSync.revKey: 5});
      await c.setCost(0.4);
      await make(c).sync(headUnit: false, phoneAlone: false);
      expect(server.row!['home'], [
        {'from': null, 'price': 0.4}
      ]);
      expect(c.tariffs.single.name, 'Ночь');
      expect(c.costPerKwh, 0.4);
      expect(await rev(), 8);
    });
    test('запись сменилась между чтением и отправкой — уходит в следующий раз',
        () async {
      server.row = _row(1);
      final c = await _load({..._owner, TariffSync.revKey: 1});
      await c.setCost(0.4);
      final s = make(c);
      server.between = () async => server.row = _row(2, home: 0.6);
      await s.sync(headUnit: true, phoneAlone: false);
      expect(c.unsent, {'home'});
      expect(c.costPerKwh, 0.4);
      server.between = null;
      await s.sync(headUnit: true, phoneAlone: false);
      expect(c.unsent, isEmpty);
      expect((server.row!['home'] as List).single['price'], 0.4);
    });
    test('правка во время запроса не теряется', () async {
      server.row = _row(3);
      final c = await _load({..._owner, TariffSync.revKey: 3});
      server.between = () => c.setCost(0.7);
      await make(c).sync(headUnit: true, phoneAlone: false);
      expect(c.costPerKwh, 0.7);
      expect((server.row!['home'] as List).single['price'], 0.7);
      expect(c.unsent, isEmpty);
      // Второй раз — пока уходит первая.
      server.between = null;
      server.duringPut = () => c.setCost(0.9);
      await c.setCost(0.8);
      await make(c).sync(headUnit: true, phoneAlone: false);
      expect((server.row!['home'] as List).single['price'], 0.8);
      expect(c.costPerKwh, 0.9);
      expect(c.unsent, {'home'});
    });
    test('запись пришла, пока правка сохраняется, — правка цела', () async {
      final c = await _load({..._owner, TariffSync.revKey: 2});
      final edit = c.setCost(0.7);
      final applied = c.applyCloud(_row(3));
      await edit;
      expect(await applied, isFalse);
      expect(c.costPerKwh, 0.7);
      expect(c.unsent, {'home'});
    });
    test('записи больше нет — старый номер забыт', () async {
      final c = await _load({..._owner, TariffSync.revKey: 5});
      await make(c).sync(headUnit: false, phoneAlone: false);
      expect(await rev(), isNull);
      expect(c.costPerKwh, 0.32);
    });
    test('нет связи, отказ и непонятный ответ тариф не трогают', () async {
      final c = await _load(_owner);
      for (final e in ['no_connection', 'http_500', 'bad_request']) {
        server.fail = e;
        await make(c).sync(headUnit: true, phoneAlone: false);
      }
      await (TariffSync((m, p, {json}) async =>
              (body: const <String, dynamic>{}, error: null))
            ..settings = c)
          .sync(headUnit: true, phoneAlone: false);
      server.fail = null;
      server.row = {'rev': 1, 'currency': 'Br', 'home': 'x', 'tariffs': 1};
      await make(c).sync(headUnit: false, phoneAlone: false);
      expect(c.costPerKwh, 0.32);
      expect(c.fastTariff!.price, 0.73);
      expect(server.puts, isEmpty);
    });
    test('после отказа сервера правка не шлётся каждую минуту', () async {
      final c = await _load(_owner);
      await c.setCost(0.4);
      final s = make(c);
      server.fail = 'bad_request';
      await s.sync(headUnit: true, phoneAlone: false);
      server.fail = null;
      await s.sync(headUnit: true, phoneAlone: false);
      expect(server.gets, 0);
    });
    test('владелец убрал цены: пустая запись применяется', () async {
      server.row = {
        'rev': 4, 'currency': null, 'home': [], 'tariffs': [] //
      };
      final c = await _load({..._owner, TariffSync.revKey: 3});
      await make(c).sync(headUnit: true, phoneAlone: false);
      expect(c.hasPrices, isFalse);
      expect(c.currencySymbol, 'Br');
    });
    test('первая встреча: пустая часть записи телефона цен головы не стирает',
        () async {
      server.row = {
        'rev': 1,
        'currency': 'Br',
        'home': [],
        'tariffs': [
          {
            'name': 'Быстрая станция',
            'kind': 'dc',
            'prices': [
              {'from': null, 'price': 0.8}
            ]
          }
        ]
      };
      final c = await _load(_owner);
      await make(c).sync(headUnit: true, phoneAlone: false);
      expect(c.costPerKwh, 0.32);
      expect(c.fastTariff!.price, 0.8);
      expect((server.row!['home'] as List).single['price'], 0.32);
    });
    test('архив: старый тариф уступает, своя правка уходит при том же номере',
        () async {
      // Архив снят при записи 3 с неотправленной правкой.
      const arch = {
        ..._owner,
        TariffSync.revKey: 3,
        CostSettings.unsentKey: 'home',
      };
      server.row = _row(3);
      var c = await _load(arch);
      var s = make(c);
      await s.reset();
      expect(c.unsent, isEmpty);
      await s.sync(headUnit: true, phoneAlone: false);
      expect((server.row!['home'] as List).single['price'], 0.32);

      // Запись с тех пор сменили — верна она.
      server.row = _row(9);
      c = await _load(arch);
      s = make(c);
      await s.reset();
      await s.reset(); // привязка и восстановление зовут оба
      await s.sync(headUnit: true, phoneAlone: false);
      expect(c.costPerKwh, 0.5);
      expect(server.row!['rev'], 9);
    });
    test('символ валюты без цен записи не создаёт', () async {
      final c = await _load({});
      await c.setCurrencySymbol('Br');
      await make(c).sync(headUnit: false, phoneAlone: true);
      expect(server.puts, isEmpty);
      expect(c.unsent, isEmpty);
    });
    test('дата уходит и возвращается без сдвига', () async {
      final c = await _load(_owner);
      await c.setCost(0.4, from: _day);
      expect((c.toCloud()['home'] as List).last,
          {'from': '2026-12-20', 'price': 0.4});
      await c.setUnsent({});
      expect(
          await c.applyCloud(
              jsonDecode(jsonEncode(c.toCloud())) as Map<String, dynamic>),
          isFalse);
    });
  });

  group('зарядка после поездки без конечного заряда (29.06)', () {
    Future<AppDatabase> base({required double? endSoc}) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      Future<void> trip(String u, DateTime a, DateTime b, double s0,
              double? s1) =>
          db.into(db.trips).insert(TripsCompanion.insert(
              startedAt: a,
              clientUuid: Value(u),
              endedAt: Value(b),
              startSoc: Value(s0),
              endSoc: Value(s1)));
      await trip('u-61', DateTime(2026, 6, 28, 19, 55),
          DateTime(2026, 6, 29, 8, 38), 13.9, endSoc);
      await trip('u-62', DateTime(2026, 6, 29, 10, 56),
          DateTime(2026, 6, 29, 11, 30), 78.8, 70);
      return db;
    }

    test('вид по завышенной мощности не ставится, поставленный снимается',
        () async {
      final db = await base(endSoc: null);
      final j = ChargeJournal(db, canMeasure: () => true);
      await j.tick();
      expect(j.all.single.kind, 'unknown');
      // Так запись выглядит после +254…+256.
      await db.updateCharge(
          j.all.single.id,
          const ChargesCompanion(
              kind: Value('dc'),
              onServer: Value(true),
              measuredDirty: Value(false)));
      final k = ChargeJournal(db, canMeasure: () => true);
      await k.tick();
      final c = k.all.single;
      expect(c.kind, 'unknown');
      expect(c.measuredDirty, isTrue, reason: 'уйдёт в облако');
      expect(c.energyKwh, closeTo(42.37, 0.01));
      await db.close();
    });
    test('поправка владельца остаётся', () async {
      final db = await base(endSoc: null);
      await ChargeJournal(db, canMeasure: () => true).tick();
      final id = (await db.getCharges()).single.id;
      await db.updateCharge(id,
          const ChargesCompanion(kind: Value('dc'), kindOwner: Value('dc')));
      final k = ChargeJournal(db, canMeasure: () => true);
      await k.tick();
      expect(k.all.single.shownKind, 'dc');
      await db.close();
    });
    test('с конечным зарядом правило прежнее', () async {
      final db = await base(endSoc: 13.0);
      final j = ChargeJournal(db, canMeasure: () => true);
      await j.tick();
      expect(j.all.single.kind, 'dc');
      await db.close();
    });
    test('начало помечено', () {
      ChargeTrip t(int n, int h, double? s1) => (
            id: n,
            uuid: 't$n',
            startedAt: DateTime(2026, 6, 29, h),
            endedAt: DateTime(2026, 6, 29, h, 30),
            startSoc: n == 1 ? 13.9 : 78.8,
            endSoc: s1,
            endOdometerKm: null,
          );
      expect(findSocRises([t(1, 8, null), t(2, 12, 70)]).single.startKnown,
          isFalse);
      expect(findSocRises([t(1, 8, 12), t(2, 12, 70)]).single.startKnown,
          isTrue);
    });
  });

  test('правка зарядки сообщает, что её пора отправить', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.insertCharge(ChargesCompanion.insert(
        clientUuid: 'a',
        startedAt: _day,
        endedAt: _day,
        timesExact: false,
        socStart: 30,
        socEnd: 80,
        energyKwh: 30,
        energySource: 'soc',
        kind: 'ac'));
    var calls = 0;
    final j = ChargeJournal(db, canMeasure: () => false)
      ..onOwnerEdit = () => calls++;
    await j.reload();
    await j.edit(j.all.single);
    expect(calls, 0, reason: 'ничего не изменено');
    await j.edit(j.all.single, billedKwh: const Value(43.94));
    expect(calls, 1);
    expect(j.all.single.ownerDirty, 'billed_kwh');
    await db.close();
  });

  group('разброс поездки', () {
    test('медиана снимков, пик её не двигает', () {
      expect(tripSpreadMv([6, 7]), isNull);
      expect(tripSpreadMv([6, 166, 7]), 7);
      expect(tripSpreadMv([8, 6, 10, 7]), 7.5);
    });
    test('по базе: своя поездка, чужие и без поездки не в счёт', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      for (final n in [1, 2]) {
        await db.into(db.trips).insert(
            TripsCompanion.insert(startedAt: _day.add(Duration(days: n))));
      }
      Future<void> snap(int? trip, double? mv) => db.insertSnapshot(
          SnapshotsCompanion(
              capturedAt: Value(_day),
              tripId: Value(trip),
              cellSpread: Value(mv)));
      for (final v in <double?>[5, 9, 120, null]) {
        await snap(1, v);
      }
      await snap(2, 40);
      await snap(null, 90);
      expect(await db.tripSpreads(), {1: 9.0});
      expect(await db.tripSpreads(tripId: 1), {1: 9.0});
      expect(await db.tripSpreads(tripId: 2), isEmpty);
      await db.close();
    });
  });
}
