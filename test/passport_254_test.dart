// v0.2.55+254 — паспорт по общим с сервером наборам, ссылки на паспорт, код
// батареи, норма разброса, запоздавшие строки, зарядка после поездки без
// конечного SOC. Наборы passport_check*.json те же, что в тестах сервера:
// строки выдуманные, время местное.
@Timeout(Duration(seconds: 120))
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/battery_code.dart';
import 'package:bz5_companion/data/cell_spread_norm.dart';
import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/services/battery_code_service.dart';
import 'package:bz5_companion/services/battery_day_calc.dart';
import 'package:bz5_companion/services/battery_passport.dart';
import 'package:bz5_companion/services/battery_passport_pdf.dart';
import 'package:bz5_companion/services/charge_deriver.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart';
import 'package:bz5_companion/services/passport_links.dart';

typedef _J = Map<String, dynamic>;

/// Код выдуман: дата 01.06.2025, LFP, серийный номер 0000001.
const _code = '0ABCBCD1E234FGF610000001';

/// Местное время набора без пояса: тест не зависит от пояса машины.
DateTime _at(Object? s) => DateTime.parse((s! as String).substring(0, 19));
double? _d(Object? v) => (v as num?)?.toDouble();

_J _set(String name) =>
    jsonDecode(File('test/data/$name.json').readAsStringSync()) as _J;

BatteryPassport _fromSet(_J set) {
  final input = set['input'] as _J;
  List<_J> rows(String k) => (input[k] as List).cast<_J>();
  var id = 0;
  String enc(Object? v) => jsonEncode(v);
  return BatteryPassport.build(
    now: DateTime(2026, 11, 30),
    model: set['model'] as String,
    snapshots: [
      for (final x in rows('snapshots'))
        (
          ts: _at(x['captured_at']),
          soc: _d(x['soc']),
          soh: _d(x['soh']),
          odometerKm: _d(x['odometer']),
          spreadMv: _d(x['cell_spread']),
          tempC: _d(x['battery_temp_c']),
          chargeKw: _d(x['charging_power_kw']),
          inTrip: x['in_trip'] as bool,
        )
    ],
    trips: [
      for (final x in rows('trips'))
        (
          ts: _at(x['started_at']),
          km: _d(x['distance_km']),
          kwh: _d(x['energy_used_kwh']),
          minTempC: _d(x['min_battery_temp_c']),
          maxTempC: _d(x['max_battery_temp_c']),
        )
    ],
    charges: [
      for (final x in rows('charges'))
        Charge(
          id: ++id,
          clientUuid: 'c$id',
          startedAt: _at(x['started_at']),
          endedAt: _at(x['ended_at']),
          timesExact: false,
          socStart: _d(x['soc_start'])!,
          socEnd: _d(x['soc_end'])!,
          energyKwh: _d(x['energy_kwh'])!,
          energySource: x['energy_source'] as String,
          kind: x['kind'] as String,
          kindOwner: x['kind_owner'] as String?,
          peakKw: _d(x['peak_kw']),
          dismissed: x['dismissed'] as bool,
          measuredDirty: false,
          ownerDirty: '',
          onServer: true,
        )
    ],
    days: [
      for (final x in rows('battery_days'))
        BatteryDay(
          id: ++id,
          day: x['day'] as String,
          calcVersion: x['calc_version'] as int,
          samples: x['samples'] as int,
          restSamples: x['rest_samples'] as int,
          restSpreadMv: _d(x['rest_spread_mv']),
          restSpreadMidMv: _d(x['rest_spread_mid_mv']),
          restSpreadBySoc: enc(x['rest_spread_by_soc']),
          batteryTempC: _d(x['battery_temp_c']),
          lowestCells: enc(x['lowest_cells']),
          highestCells: enc(x['highest_cells']),
          cellMinV: _d(x['cell_min_v']),
          cellMaxV: _d(x['cell_max_v']),
          insulationMohm: _d(x['insulation_mohm']),
          insulationMinMohm: _d(x['insulation_min_mohm']),
          insulationSamples: x['insulation_samples'] as int,
          odometerKm: _d(x['odometer_km']),
          dirty: false,
          rejected: false,
        )
    ],
    measured: [
      for (final x in rows('soh_history'))
        (
          at: _at(x['computed_at']),
          pct: _d(x['soh_ah_pct'])!,
          coveredPct: _d(x['delta_soc_covered'])!,
        )
    ],
  );
}

BatteryPassport _read(_J j,
        {String? vin, String? batteryCode, PassportLinkRef? link}) =>
    BatteryPassport.fromJson(j,
        createdAt: DateTime(2026, 12, 24),
        vin: vin,
        batteryCode: batteryCode,
        link: link);

/// Время данных у сервера в UTC, в наборе пояс +03:00.
_J _expected(_J set) {
  final e = _J.of(set['expected'] as _J);
  e['data_until'] = DateTime.parse(e['data_until'] as String)
      .add(const Duration(hours: 3))
      .toIso8601String()
      .substring(0, 19);
  return e;
}

ByteData _font(String n) => ByteData.sublistView(
    File('assets/fonts/IBMPlexSans-$n.ttf').readAsBytesSync());

Future<List<int>> _pdf(BatteryPassport p, String locale) =>
    renderBatteryPassport((
      data: p,
      locale: locale,
      regular: _font('Regular'),
      semiBold: _font('SemiBold'),
    ));

/// Раздел §4.5 сервера: ссылки одной машины.
class _Server {
  final List<_J> links = [];
  final Set<String> dead = {};
  final List<(String, String)> calls = [];
  final List<_J> created = [];

  /// Ответ потеряется: сервер всё сделал, приложение не узнало.
  bool loseAnswer = false;

  /// Ошибка вместо ответа: код HTTP и `error.code`.
  (int, String)? fail;
  int _n = 0;

  static http.Response json(Object? body, [int code = 200]) =>
      http.Response(jsonEncode(body), code,
          headers: {'content-type': 'application/json'});

  static http.Response error(int code, String name) => json({
        'detail': {
          'error': {'code': name}
        }
      }, code);

  _J _open(_J link) => _J.of(link)..remove('passport');

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.path;
    if (path.startsWith('/v1/data/ingest/')) {
      calls.add(('INGEST', path.split('/').last));
      final items = (jsonDecode(r.body) as Map)['items'] as List;
      return json({'received': items.length});
    }
    if (!path.startsWith('/v2/passport/links')) return json(<String, Object>{});
    expect(r.headers['authorization'], 'Bearer dev1.secret');
    calls.add((r.method, path));
    if (fail case final (int, String) f) return error(f.$1, f.$2);
    final part = path.split('/').skip(4).toList();
    if (part.isEmpty && r.method == 'GET') {
      return json({'links': links.map(_open).toList()});
    }
    if (part.isEmpty) {
      final b = jsonDecode(r.body) as _J;
      created.add(b);
      final uuid = b['client_uuid'] as String;
      if (dead.contains(uuid)) return error(409, 'link_inactive');
      final old = links.where((l) => l['client_uuid'] == uuid);
      if (old.isEmpty) {
        links.add({
          'id': 'id${++_n}',
          'client_uuid': uuid,
          'url': 'https://example.test/p/$_n',
          'computed_at': '2026-12-24T09:00:0$_n.563379Z',
          'expires_at': '2027-01-23T09:00:00.563379Z',
          'tz': b['tz'],
          'passport': _set('passport_check')['expected'],
        });
      }
      final link = links.firstWhere((l) => l['client_uuid'] == uuid);
      if (loseAnswer) throw const SocketException('connection reset');
      return json(link, old.isEmpty ? 201 : 200);
    }
    final found = links.where((l) => l['id'] == part.first);
    if (r.method == 'DELETE') {
      for (final l in found.toList()) {
        dead.add(l['client_uuid'] as String);
        links.remove(l);
      }
      return http.Response('', 204);
    }
    if (found.isEmpty) return error(404, 'link_not_found');
    if (r.method == 'GET') return json(found.single);
    found.single['expires_at'] = '2027-02-01T00:00:00Z';
    return json(_open(found.single));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('общие наборы', () {
    for (final name in ['passport_check', 'passport_check_2']) {
      test('$name сходится с ожидаемым', () {
        final set = _set(name);
        final got = jsonDecode(jsonEncode(_fromSet(set).toJson())) as _J;
        got['data_until'] = DateTime.parse(got['data_until'] as String)
            .toLocal()
            .toIso8601String()
            .substring(0, 19);
        final want = _expected(set);
        expect(got.keys.toSet(), want.keys.toSet());
        for (final k in want.keys) {
          expect(got[k], want[k], reason: k);
        }
      });
    }

    test('числа сервера читаются и отдаются без изменений', () {
      for (final name in ['passport_check', 'passport_check_2']) {
        final j = _set(name)['expected'] as _J;
        expect(jsonDecode(jsonEncode(_read(j).toJson())), j);
      }
    });

    test('рост: в полтора раза, на 3 мВ и больше 30 мВ', () {
      SpreadTrend trend(double a, double b) => BatteryPassport.build(
            now: DateTime(2026, 12, 1),
            model: 'bZ5',
            snapshots: [
              for (final (m, mv) in [(9, a), (10, a), (11, b)])
                for (var i = 0; i < 30; i++)
                  (
                    ts: DateTime(2026, m, 5, 10, i),
                    soc: 60,
                    soh: 97,
                    odometerKm: m * 1000.0 + i,
                    spreadMv: mv,
                    tempC: 10,
                    chargeKw: null,
                    inTrip: true,
                  )
            ],
            trips: const [],
            charges: const [],
            days: const [],
            measured: const [],
          ).spreadTrend!;
      for (final (a, b, grew) in [
        (5.0, 8.0, false), // мало для вывода: обычны и 30
        (20.0, 30.0, false),
        (20.1, 30.1, false),
        (20.2, 30.3, true), // ровно в полтора раза
        (20.0, 30.1, true),
        (29.0, 31.0, false), // больше обычного, но не вырос
        (40.0, 59.9, false),
      ]) {
        expect(trend(a, b).grew, grew, reason: '$a → $b');
      }
    });

    test('PDF: ссылка, оба языка, длинные значения, пустой ответ', () async {
      final j = _set('passport_check')['expected'] as _J;
      final link = (
        url: 'https://carbridge.neardo.work/p/${'x' * 32}',
        expiresAt: DateTime(2027, 1, 23),
      );
      final months = [
        for (var m = 1; m <= 12; m++) '2026-${'$m'.padLeft(2, '0')}'
      ];
      final long = {
        ...j,
        'battery': {'made': '2025-06-01', 'type': 'other'},
        'odometer_km': 234567.8,
        'months': months,
        'km_by_month': {for (final m in months) m: 12345.0},
        'soh_steps': [
          {'day': '2026-01-01', 'km': 1000.5, 'soh': 97.0},
          {'day': '2026-06-01', 'km': 180000.0, 'soh': 40.0},
        ],
      };
      final empty = {for (final k in j.keys) k: null};
      final hidden = {
        ...empty,
        'charges': {
          for (final k in (j['charges'] as _J).keys) k: null,
          'count': 0, 'kwh': 0.0, 'exact': 0, 'hidden': 3, //
          'kind_by_owner': 0, 'to95': 0, 'below20': 0, 'below10': 0,
          for (final k in ['ac', 'dc', 'unknown']) k: {'count': 0, 'kwh': 0.0},
        },
      };
      final before = await _pdf(_read(j), 'ru');
      for (final l in ['ru', 'en']) {
        for (final x in [j, long, empty, hidden]) {
          final b = await _pdf(
              _read(x,
                  vin: 'LFM00000000000000', batteryCode: _code, link: link),
              l);
          expect(String.fromCharCodes(b.take(5)), '%PDF-');
        }
      }
      final with_ = await _pdf(_read(j, link: link), 'ru');
      expect(with_.length, greaterThan(before.length));
    });
  });

  group('код батареи', () {
    final now = DateTime(2026, 12, 24);
    BatteryInfo? info(String c) => BatteryCode.parse(c, now: now)?.info;
    String made(String d) => _code.replaceRange(14, 17, d);

    test('дата и тип', () {
      expect(info(_code), (made: DateTime(2025, 6), type: 'LFP'));
      expect(info('sn: $_code\u0000')?.type, 'LFP');
      expect(info(made('FC0'))?.made, DateTime(2025, 12, 31));
      expect(info(made('GCA'))?.made, DateTime(2026, 12, 10));
      expect(info(made('951'))?.made, DateTime(2019, 5));
    });
    test('непонятное остаётся пустым, а не догадкой', () {
      expect(info(made('FD1'))?.made, isNull, reason: 'месяц 13');
      expect(info(made('F20'))?.made, isNull, reason: '31 февраля');
      expect(info(made('HCA'))?.made, isNull, reason: 'из будущего');
      expect(info(made('FI1'))?.made, isNull, reason: 'буквы I нет');
      expect(info(_code.replaceRange(4, 5, 'X')),
          (made: DateTime(2025, 6), type: null));
      expect(info(_code.substring(1)), isNull);
      expect(info('${_code}A'), isNull);
      expect(info('$_code ${made('FC0')}'), isNull, reason: 'два кода');
    });
    test('туда и обратно; чужие значения отбрасываются', () {
      expect(batteryInfoJson(info(_code)),
          {'made': '2025-06-01', 'type': 'LFP'});
      expect(parseBatteryInfo({'made': '2025-06-01', 'type': 'LFP'}),
          info(_code));
      expect(parseBatteryInfo({'made': '01.06.2025', 'type': 'gold'}), isNull);
      expect(batteryInfoJson((made: null, type: null)), isNull);
    });
    test('голова хранит код, телефону и журналу — только дата и тип',
        () async {
      SharedPreferences.setMockInitialValues({});
      final lines = <String>[];
      final saved = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => lines.add(m ?? '');
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      var reads = 0;
      final head = BatteryCodeService(db, read: () async {
        reads++;
        return reads > 1 ? _code : 'busy';
      })
        ..headUnitCheck = () => true;
      expect(await head.info(), isNull);
      expect(await head.info(), isNull);
      expect(reads, 1, reason: 'чтение одно за запуск');
      expect(await head.tripPatch(), isNull);
      await head.offer(_code, 'event');
      expect(head.code, _code);
      final patch = await head.tripPatch();
      expect(jsonDecode(patch!), {
        'v': 1,
        'bat': {'made': '2025-06-01', 'type': 'LFP'}
      });
      // Следующий запуск помнит без чтения.
      final again = BatteryCodeService(db, read: () async => fail('чтение'))
        ..headUnitCheck = () => true;
      expect((await again.info())?.type, 'LFP');

      SharedPreferences.setMockInitialValues({});
      final phone = BatteryCodeService(db, read: () async => fail('чтение'));
      expect(await phone.info(), isNull);
      await db.into(db.trips).insert(TripsCompanion.insert(
          startedAt: DateTime(2026, 12, 23), extra: Value(patch)));
      await db.into(db.trips).insert(TripsCompanion.insert(
          startedAt: DateTime(2026, 12, 24),
          extra: const Value('{"v":1,"ev":{}}')));
      expect(await phone.info(), (made: DateTime(2025, 6), type: 'LFP'));
      expect(phone.code, isNull);
      expect(await phone.tripPatch(), isNull);
      debugPrint = saved;
      expect(lines.where((l) => l.startsWith('BatteryCode:')), hasLength(2));
      expect(lines.join('\n'), isNot(contains(_code.substring(16))));
      await db.close();
    });
  });

  test('норма разброса: у краёв заряда своя мерка', () {
    expect(spreadLevel(50, 60), SpreadLevel.usual);
    expect(spreadLevel(51, 60), SpreadLevel.raised);
    expect(spreadLevel(100, 20), SpreadLevel.raised);
    expect(spreadLevel(101, 89.9), SpreadLevel.high);
    // v0.2.57+256: до 50 мВ — норма при любом заряде, больше — край.
    expect(spreadLevel(50, 100), SpreadLevel.usual);
    expect(spreadLevel(5, 19.9), SpreadLevel.usual);
    expect(spreadLevel(50, null), SpreadLevel.usual);
    expect(spreadLevel(51, null), SpreadLevel.unrated);
    expect(spreadLevel(51, 90), SpreadLevel.usualFull);
    expect(spreadLevel(200, 100), SpreadLevel.usualFull);
    expect(spreadLevel(60, 19.9), SpreadLevel.usualLow);
    // Больше, чем видели у края: ни «обычно», ни тревоги.
    expect(spreadLevel(201, 100), SpreadLevel.unrated);
    expect(spreadLevel(201, 5), SpreadLevel.unrated);
  });

  test('запоздавшие строки не сбивают день, перевод часов назад виден', () {
    final t0 = DateTime(2026, 12, 20, 12);
    var id = 0;
    List<BatterySignal> rows(DateTime from, int n) => [
          for (var i = 0; i < n; i++)
            for (final (name, v) in [
              ('soc_precise', 60.0),
              ('battery_temp_bigdata', 7.0),
              ('cell_v_lowest', 3.300),
              ('cell_v_highest', 3.306),
              ('pack_current', 1.0),
            ])
              (
                id: ++id,
                ts: from.add(Duration(seconds: i * 10)),
                name: name,
                v: v,
                tripId: null,
              )
        ];
    int samples(List<BatterySignal> s) {
      final c = BatteryDayCalc();
      s.forEach(c.add);
      return c.totals.single.samples;
    }

    final a = rows(t0, 60), b = rows(t0.add(const Duration(minutes: 10)), 60);
    final clean = samples([...a, ...b]);
    final late = [
      for (final s in rows(t0.subtract(const Duration(minutes: 25)), 1))
        (id: s.id, ts: s.ts, name: s.name, v: s.v + 0.05, tripId: null)
    ];
    expect(samples([...a, ...late, ...b]), clean);
    // Часы назад на час: строки продолжают считаться.
    final back = rows(t0.subtract(const Duration(hours: 1)), 60);
    expect(samples([...a, ...back]), greaterThan(samples(a) + 55));
  });

  test('зарядка после поездки без конечного SOC', () {
    ChargeTrip t(int n, int h, double? s0, double? s1) => (
          id: n,
          uuid: 't$n',
          startedAt: DateTime(2026, 6, 29, h),
          endedAt: DateTime(2026, 6, 29, h, 30),
          startSoc: s0,
          endSoc: s1,
          endOdometerKm: null,
        );
    final r = findSocRises([t(1, 8, 13.9, null), t(2, 12, 78.8, 70)]);
    expect(r, hasLength(1));
    expect(findSocRises([t(1, 8, null, null), t(2, 12, 78.8, 70)]), isEmpty);
    expect(findSocRises([t(1, 8, 80, null), t(2, 12, 78.8, 70)]), isEmpty);
  });

  group('ссылки', () {
    late AppDatabase db;
    late _Server server;
    late CloudSyncService cloud;
    late PassportLinksService svc;
    final saved = debugPrint;
    final battery = BatteryCode.parse(_code)!.info;

    PassportLinksService make({String? tz = 'Europe/Minsk'}) =>
        PassportLinksService(cloud, zone: () async => tz);
    int posts() => server.calls
        .where((c) => c == ('POST', '/v2/passport/links'))
        .length;
    Future<String?> pending() async => (await SharedPreferences.getInstance())
        .getString(PassportLinksService.pendingKey);

    setUp(() async {
      debugPrint = (String? m, {int? wrapWidth}) {};
      SharedPreferences.setMockInitialValues({
        'cloud_sync_uuid_map_initial_done': true,
        'trip_end_anchor_backfill_147': true,
        'cloud_sync_enabled': true,
        'cloud_sync_device_id': 'd1',
      });
      FlutterSecureStorage.setMockInitialValues(
          {'cloud_sync_client_token': 'dev1.secret'});
      db = AppDatabase.forTesting(NativeDatabase.memory());
      server = _Server();
      cloud = CloudSyncService(
          db: db,
          httpClient: MockClient(server.handle),
          sleep: (_) async {});
      await cloud.init();
      svc = make();
    });
    tearDown(() async {
      while (cloud.status == CloudSyncStatus.syncing) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      cloud.dispose();
      await db.close();
      debugPrint = saved;
    });

    test('создание: сначала отправка, числа без второго запроса', () async {
      while (cloud.status == CloudSyncStatus.syncing) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await db.into(db.trips).insert(TripsCompanion.insert(
          startedAt: DateTime(2026, 12, 23, 10),
          endedAt: Value(DateTime(2026, 12, 23, 11)),
          clientUuid: const Value('01900000-0000-7000-8000-000000000009')));
      server.calls.clear();
      await svc.create(battery);
      expect(svc.error, isNull);
      expect(server.calls.indexOf(('INGEST', 'trips')), greaterThanOrEqualTo(0));
      expect(server.calls.last, ('POST', '/v2/passport/links'));
      final body = server.created.single;
      expect(body.keys, {'client_uuid', 'tz', 'battery'});
      expect(body['tz'], 'Europe/Minsk');
      expect(body['battery'], {'made': '2025-06-01', 'type': 'LFP'});
      final link = svc.links!.single;
      expect(link.url, 'https://example.test/p/1');
      expect(link.expiresAt.toUtc().day, 23);
      expect(await svc.passportOf(link), _set('passport_check')['expected']);
      expect(server.calls.last.$1, 'POST');
      expect(await pending(), isNull);
      // После перезапуска числа берутся у этой ссылки.
      final next = make();
      await next.refresh();
      expect(await next.passportOf(next.links!.single),
          _set('passport_check')['expected']);
      expect(server.calls.last, ('GET', '/v2/passport/links/id1'));
    });

    test('ответ потерян: повтор отдаёт ту же ссылку', () async {
      server.loseAnswer = true;
      await svc.create(null);
      expect(svc.error, 'no_connection');
      expect(svc.links, isNull);
      server.loseAnswer = false;
      svc = make(); // приложение перезапустили
      await svc.create(null);
      expect(server.links, hasLength(1));
      expect(svc.links!.single.id, 'id1');
      expect(server.created.first.containsKey('battery'), isFalse);
      await svc.create(null);
      expect(server.links, hasLength(2));
      expect(svc.links!.map((l) => l.id), ['id2', 'id1']);
    });

    test('ответ потерян, ссылка нашлась в списке: новая — новая', () async {
      server.loseAnswer = true;
      await svc.create(null);
      server.loseAnswer = false;
      await svc.refresh();
      expect(svc.links, hasLength(1));
      expect(await pending(), isNull);
      await svc.create(null);
      expect(server.links, hasLength(2));
    });

    test('незаконченную уже отключили: новый номер, одна попытка', () async {
      server.loseAnswer = true;
      await svc.create(null);
      server.loseAnswer = false;
      server.dead.add(server.links.single['client_uuid'] as String);
      server.links.clear();
      await svc.create(null);
      expect(svc.error, isNull);
      expect(server.links, hasLength(1));
      server.fail = (409, 'link_inactive');
      final n = posts();
      await svc.create(null);
      expect((svc.error, posts()), ('link_inactive', n + 2));
    });

    test('продлить, отключить, пропавшая ссылка', () async {
      await svc.create(null);
      await svc.create(null);
      final b = svc.links!.first, a = svc.links!.last;
      await svc.extend(a);
      expect(svc.links!.last.expiresAt, DateTime.utc(2027, 2).toLocal());
      expect(svc.links!.first.expiresAt, b.expiresAt);
      await svc.revoke(b);
      expect((svc.error, svc.links!.single.id), (null, 'id1'));
      server.links.clear(); // отключили с телефона
      await svc.extend(a);
      expect((svc.error, svc.links!.length), ('link_not_found', 0));
    });

    test('ошибки остаются кодами, список не теряется', () async {
      await svc.create(null);
      for (final f in [
        (409, 'too_many_links'),
        (409, 'no_data'),
        (403, 'account_deletion_pending'),
        (429, 'rate_limited'),
      ]) {
        server.fail = f;
        await svc.create(null);
        expect((svc.error, svc.links!.length, svc.busy), (f.$2, 1, false));
      }
      server.fail = null;
      svc = make(tz: null);
      final n = posts();
      await svc.create(null);
      expect((svc.error, posts()), ('bad_timezone', n));
    });
  });
}
