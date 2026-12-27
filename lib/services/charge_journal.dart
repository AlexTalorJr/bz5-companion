/// v0.2.53+252 — ЖУРНАЛ ЗАРЯДОК.
///
/// На голове раз в [_every] ищет зарядки в уже записанных показаниях
/// (charge_deriver.dart) и ведёт таблицу `charges`: новая стоянка — новая
/// строка, известная — уточнение. На телефоне измерений не бывает: строки
/// приходят из облака, а человек правит цену, счётчик и место.
///
/// О HAL и облаке сервис не знает — только ответы колбэков (AA2).
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database.dart';
import 'charge_deriver.dart';

/// Имена полей владельца на сервере (§3.13).
const List<String> kChargeOwnerFields = [
  'kind_owner',
  'price_per_kwh',
  'currency',
  'billed_kwh',
  'place',
  'dismissed',
];

/// Добавить имена полей в список неотправленных.
String addOwnerDirty(String now, Iterable<String> fields) =>
    ({...now.split(',').where((e) => e.isNotEmpty), ...fields}.toList()
          ..sort())
        .join(',');

extension ChargeView on Charge {
  /// Вид с поправкой владельца.
  String get shownKind => kindOwner ?? kind;
}

class ChargeJournal extends ChangeNotifier {
  ChargeJournal(this._db, {required bool Function() canMeasure})
      : _canMeasure = canMeasure;

  final AppDatabase _db;

  /// Голова, поток пошёл (фоновые поездки уже собраны), восстановление из
  /// облака закончено, зарядка сейчас не идёт.
  final bool Function() _canMeasure;

  static const Duration _every = Duration(seconds: 30);
  static const String seenKey = 'charge_card_seen';

  Timer? _timer;
  Future<void>? _running;
  int _lastId = 0;

  /// Сколько поездок было при последнем проходе по SOC: восстановление и
  /// привязка добавляют их посреди жизни процесса.
  int _socTrips = -1;
  final List<EnergyFrame> _frames = [];
  final List<({int id, double v})> _soc = [];
  final List<({int id, double v})> _types = [];

  /// Записи без вида, по которым точек мощности больше не прибавится:
  /// второй раз за процесс их не разбирать.
  final Set<String> _kindDone = {};

  /// Записи по SOC, у которых начало ненадёжно ([SocRise.startKnown]).
  final Set<String> _looseStart = {};

  /// Владелец исправил запись — отправить, не дожидаясь очередного цикла.
  void Function()? onOwnerEdit;

  List<Charge> _all = const [];
  String? _seen;
  bool _loaded = false;

  /// Все записи, новые первыми, вместе со скрытыми.
  List<Charge> get all => _all;

  bool get isLoaded => _loaded;

  /// Записи для списка и расчётов.
  List<Charge> get charges => [
        for (final c in _all)
          if (!c.dismissed) c
      ];

  /// Последняя зарядка, если владелец её карточку ещё не видел. Старше
  /// суток не показывается: после обновления журнал заполняется прошлым.
  Charge? get fresh {
    for (final c in _all) {
      if (c.dismissed) continue;
      final age = DateTime.now().difference(c.endedAt);
      return c.energySource == 'bms' &&
              c.clientUuid != _seen &&
              age < const Duration(hours: 24)
          ? c
          : null;
    }
    return null;
  }

  Future<void> start() async {
    _timer ??= Timer.periodic(_every, (_) => unawaited(tick()));
    await reload();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  Future<void> reload() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _seen = prefs.getString(seenKey);
      _all = await _db.getCharges();
      _loaded = true;
      notifyListeners();
    } catch (e) {
      debugPrint('Charges: list not read — $e');
    }
  }

  /// Карточку закрыли или открыли.
  Future<void> markSeen(Charge c) async {
    _seen = c.clientUuid;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(seenKey, c.clientUuid);
  }

  /// Правка владельца. Пишутся и помечаются к отправке только переданные
  /// поля: остальные мог поменять телефон.
  Future<void> edit(
    Charge c, {
    Value<String?> kindOwner = const Value.absent(),
    Value<double?> pricePerKwh = const Value.absent(),
    Value<String?> currency = const Value.absent(),
    Value<double?> billedKwh = const Value.absent(),
    Value<String?> place = const Value.absent(),
    Value<bool> dismissed = const Value.absent(),
  }) async {
    final fields = [
      if (kindOwner.present) 'kind_owner',
      if (pricePerKwh.present) 'price_per_kwh',
      if (currency.present) 'currency',
      if (billedKwh.present) 'billed_kwh',
      if (place.present) 'place',
      if (dismissed.present) 'dismissed',
    ];
    if (fields.isEmpty) return;
    await _db.transaction(() async {
      // Свежая строка: пока окно было открыто, могла пройти отправка.
      final now = await _db.getCharge(c.id);
      if (now == null) return;
      await _db.updateCharge(
          c.id,
          ChargesCompanion(
            kindOwner: kindOwner,
            pricePerKwh: pricePerKwh,
            currency: currency,
            billedKwh: billedKwh,
            place: place,
            dismissed: dismissed,
            ownerDirty: Value(addOwnerDirty(now.ownerDirty, fields)),
          ));
    });
    await reload();
    onOwnerEdit?.call();
  }

  /// Один проход. Повторный вызов во время прохода ждёт его же.
  Future<void> tick() =>
      _running ??= _pass().whenComplete(() => _running = null);

  Future<void> _pass() async {
    if (!_canMeasure()) return;
    try {
      final changed = await _derive();
      if (changed) await reload();
    } catch (e) {
      debugPrint('Charges: pass failed — $e');
    }
  }

  /// Дочитать новые строки. Первый проход идёт по всей таблице (до
  /// миллионов строк, индекса по имени нет) — частями, чтобы между ними
  /// проходили записи живого потока.
  Future<void> _readNew() async {
    const step = 100000;
    final max = await _db.maxHalSampleId();
    // Импорт базы другой длины начал счёт заново.
    if (max < _lastId) _lastId = 0;
    while (_lastId < max) {
      final upTo = _lastId + step < max ? _lastId + step : max;
      for (final r in await _db.halSignalsAfterId(
          _lastId,
          const ['gb_remaining_energy_kwh', 'soc_precise', 'fh_charging_type'],
          upToId: upTo)) {
        switch (r.name) {
          case 'gb_remaining_energy_kwh':
            _frames.add((id: r.id, ts: r.ts, kwh: r.v, tripId: r.tripId));
          case 'soc_precise':
            if (r.v > 0 && r.v <= 100) _soc.add((id: r.id, v: r.v));
          case 'fh_charging_type':
            _types.add((id: r.id, v: r.v));
        }
      }
      _lastId = upTo;
    }
  }

  Future<bool> _derive() async {
    final had = _frames.length;
    await _readNew();
    final trips = await _db.chargeTrips();
    if (_frames.length == had && trips.length == _socTrips) return false;

    var changed = false;
    final rises = findEnergyRises(_frames, trips);
    for (final r in rises) {
      if (await _applyRise(r)) changed = true;
    }
    if (trips.length != _socTrips) {
      // После кадров остатка: стоянка, которую они уже описали, вторую
      // запись по SOC не получит.
      if (await _applySocRises(findSocRises(trips))) changed = true;
      _socTrips = trips.length;
    }
    if (await _fillKinds()) changed = true;
    // Дальше нужны только последние стоянки.
    if (_frames.length > 6000) _frames.removeRange(0, _frames.length - 3000);
    if (_soc.length > 6000) _soc.removeRange(0, _soc.length - 3000);
    if (_types.length > 6000) _types.removeRange(0, _types.length - 3000);
    return changed;
  }

  /// v0.2.54+253: вид записей, где машина его не назвала, — по мощности
  /// ([chargeKindByPower]). Меняется только вид: точная запись остаётся
  /// точной, поправка владельца (`kindOwner`) не трогается.
  /// v0.2.58+257: у записи с ненадёжным началом вид мог быть поставлен по
  /// завышенной мощности (29.06) — он пересчитывается и снимается.
  Future<bool> _fillKinds() async {
    bool loose(Charge c) =>
        c.energySource == 'soc' && _looseStart.contains(c.clientUuid);
    bool open(Charge c) =>
        (c.kind == 'unknown' || loose(c)) && !_kindDone.contains(c.clientUuid);
    if (!(await _db.getCharges()).any(open)) return false;
    final points = await _db.chargingPowerPoints(kAcMinKw);
    final n = await _db.transaction(() async {
      final rows = await _db.getCharges();
      var n = 0;
      for (final c in rows.where(open)) {
        final kind = chargeKindByPower(
          from: c.startedAt,
          to: c.endedAt,
          kwh: c.energyKwh,
          points: points,
          others: [
            for (final o in rows)
              if (o.id != c.id) (from: o.startedAt, to: o.endedAt)
          ],
          startKnown: !loose(c),
        );
        if (kind == c.kind) {
          // Последний снимок зарядки пишется в первые минуты после неё.
          if (DateTime.now().difference(c.endedAt) >
              const Duration(minutes: 10)) {
            _kindDone.add(c.clientUuid);
          }
          continue;
        }
        await _db.updateCharge(
            c.id,
            ChargesCompanion(
                kind: Value(kind), measuredDirty: const Value(true)));
        n++;
      }
      return n;
    });
    if (n > 0) debugPrint('Charges: kind found by power for $n charge(s)');
    return n > 0;
  }

  /// SOC у границ подъёма. Нет ни одного отсчёта — доля от ёмкости.
  (double, double) _socAround(EnergyRise r) {
    double? a, b;
    for (final s in _soc) {
      if (s.id <= r.firstId) a = s.v;
      if (s.id > r.firstId && s.id <= r.lastId) b = s.v;
      if (s.id > r.lastId) {
        // Кадр SOC идёт сразу за кадром остатка.
        if (b == null || s.id - r.lastId < 200) b = s.v;
        break;
      }
    }
    double share(double kwh) => (kwh / kPackKwh * 100).clamp(0, 100);
    return (a ?? share(r.startKwh), b ?? share(r.endKwh));
  }

  /// Запись той же стоянки: по ключу или по пересечению времени (ключ мог
  /// разойтись, если поездку перед зарядкой собрали позже).
  static Charge? _same(
      List<Charge> rows, String uuid, DateTime from, DateTime to) {
    for (final c in rows) {
      if (c.clientUuid == uuid) return c;
    }
    for (final c in rows) {
      if (sameStop(c.startedAt, c.endedAt, from, to)) return c;
    }
    return null;
  }

  /// Нечего менять: запись уже по остатку батареи и не меньше. Меньше
  /// прежнего бывает, когда часть кадров стоянки уже вычищена.
  static bool _enough(Charge? old, EnergyRise r) =>
      old != null &&
      old.energySource == 'bms' &&
      r.kwh < old.energyKwh + 0.05;

  Future<bool> _applyRise(EnergyRise r) async {
    final uuid = chargeUuid(r.trip.uuid!);
    if (_enough(_same(_all, uuid, r.startedAt, r.endedAt), r)) return false;
    final (s0, s1) = _socAround(r);
    final kind = chargeKind([
      for (final t in _types)
        if (t.id >= r.firstId && t.id <= r.lastId) t.v
    ]);
    final peak = r.exact
        ? chargePeakKw([
            for (final x in await _db.halSignalsAfterId(
                r.firstId - 1, const ['pack_current', 'pack_voltage'],
                upToId: r.lastId))
              (name: x.name, v: x.v)
          ])
        : null;
    final done = await _db.transaction(() async {
      final old = _same(await _db.getCharges(), uuid, r.startedAt, r.endedAt);
      if (_enough(old, r)) return false;
      final m = ChargesCompanion(
        startedAt: Value(r.startedAt),
        endedAt: Value(r.endedAt),
        timesExact: Value(r.exact),
        socStart: Value(s0),
        socEnd: Value(s1),
        energyKwh: Value(r.kwh),
        energySource: const Value('bms'),
        kind: Value(kind == 'unknown' ? (old?.kind ?? kind) : kind),
        peakKw: Value(peak),
        odometerKm: Value(r.trip.endOdometerKm),
        measuredDirty: const Value(true),
      );
      if (old == null) {
        await _db.insertCharge(m.copyWith(clientUuid: Value(uuid)));
      } else {
        await _db.updateCharge(old.id, m);
      }
      return true;
    });
    if (!done) return false;
    debugPrint('Charges: recorded '
        '+${r.kwh.toStringAsFixed(1)} kWh ${s0.toStringAsFixed(0)}→'
        '${s1.toStringAsFixed(0)} % kind=$kind '
        '${r.exact ? 'exact' : 'bounds'} ${r.startedAt}..${r.endedAt}'
        '${peak == null ? '' : ' peak ${peak.toStringAsFixed(0)} kW'} '
        'after trip ${r.trip.id}');
    return true;
  }

  Future<bool> _applySocRises(List<SocRise> rises) =>
      _db.transaction(() async {
        final rows = await _db.getCharges();
        var n = 0;
        for (final r in rises) {
          final uuid = chargeUuid(r.trip.uuid!);
          final old = _same(rows, uuid, r.startedAt, r.endedAt);
          if (!r.startKnown) _looseStart.add(old?.clientUuid ?? uuid);
          if (old != null) continue;
          await _db.insertCharge(ChargesCompanion(
            clientUuid: Value(uuid),
            startedAt: Value(r.startedAt),
            endedAt: Value(r.endedAt),
            timesExact: const Value(false),
            socStart: Value(r.socStart),
            socEnd: Value(r.socEnd),
            energyKwh: Value(r.kwh),
            energySource: const Value('soc'),
            kind: const Value('unknown'),
            odometerKm: Value(r.trip.endOdometerKm),
          ));
          n++;
        }
        if (n > 0) debugPrint('Charges: $n past charge(s) added from trip SOC');
        return n > 0;
      });
}
