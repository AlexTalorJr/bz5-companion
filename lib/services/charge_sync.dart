/// v0.2.53+252 — ОБМЕН ЖУРНАЛОМ ЗАРЯДОК С ОБЛАКОМ (CLIENT_API §3.13).
///
/// Измерения шлёт только голова, поля владельца — кто их поменял. Сервер
/// меняет только те поля, чьи ключи есть в запросе, поэтому правка уходит
/// одними изменёнными полями и чужую не затирает.
///
/// Приём — своим запросом `?entity=charges` со своим курсором: основного
/// приёма на голове нет, а цену владелец меняет и с телефона. Приём идёт
/// первым: после новой привязки сначала видно, что сервер уже знает.
///
/// Сетью и таймерами владеет CloudSyncService, сюда он отдаёт два вызова.
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database.dart';
import 'charge_deriver.dart' show sameStop;
import 'charge_journal.dart' show addOwnerDirty;

typedef ChargePost = Future<Map<String, dynamic>> Function(
    Map<String, dynamic> body);

/// Страница приёма начиная с [since]; null — сервер сущности не знает.
typedef ChargePull = Future<Map<String, dynamic>?> Function(int since);

class ChargeSync {
  ChargeSync(this._db, {required ChargePost post, required ChargePull pull})
      : _post = post,
        _pull = pull;

  final AppDatabase _db;
  final ChargePost _post;
  final ChargePull _pull;

  static const String cursorKey = 'cloud_charges_cursor';
  static const Duration pullEvery = Duration(minutes: 5);
  static const int _batch = 200;

  Stopwatch? _sincePull;

  /// Из облака пришли изменения — журнал перечитает список.
  void Function()? onApplied;

  /// Устройство сменило запись в облаке или владелец просил отправить всё
  /// заново.
  Future<void> reset() async {
    _sincePull = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(cursorKey);
      await _db.forgetChargesOnServer();
    } catch (e) {
      debugPrint('Charges: sync state not reset — $e');
    }
  }

  // ── приём ──

  /// Раз в [pullEvery]. Курсор сохраняется после каждой страницы: строки
  /// применяются по ключу, повтор безвреден.
  Future<void> pull({required bool headUnit}) async {
    final w = _sincePull;
    if (w != null && w.elapsed < pullEvery) return;
    final prefs = await SharedPreferences.getInstance();
    var since = prefs.getInt(cursorKey) ?? 0;
    var applied = 0;
    while (true) {
      final resp = await _pull(since);
      if (resp == null) return;
      for (final raw in (resp['items'] as List?) ?? const []) {
        if (raw is Map<String, dynamic> &&
            raw['entity'] == 'charges' &&
            await _db.transaction(() => _apply(raw, headUnit: headUnit))) {
          applied++;
        }
      }
      final next = resp['next_since'];
      final more =
          resp['has_more'] == true && next is int && next > since;
      if (next is int && next > since) since = next;
      await prefs.setInt(cursorKey, since);
      if (!more) break;
    }
    _sincePull = Stopwatch()..start();
    if (applied > 0) {
      debugPrint('Charges: $applied row(s) from cloud, cursor $since');
      onApplied?.call();
    }
  }

  Future<bool> _apply(Map<String, dynamic> raw,
      {required bool headUnit}) async {
    final uuid = raw['client_uuid'];
    if (uuid is! String) return false;
    final rows = await _db.getCharges();
    Charge? old;
    for (final c in rows) {
      if (c.clientUuid == uuid) old = c;
    }
    if (raw['deleted_at'] != null) {
      if (old == null) return false;
      await _db.deleteCharge(old.id);
      return true;
    }
    final d = raw['data'];
    if (d is! Map<String, dynamic>) return false;
    final m = _measured(d);
    if (m == null) {
      debugPrint('Charges: row $uuid from cloud skipped (bad shape)');
      return false;
    }
    // Та же стоянка под другим ключом, ещё не отправленная: ключ берётся
    // серверный, правки владельца остаются.
    if (old == null) {
      for (final c in rows) {
        if (!c.onServer &&
            sameStop(c.startedAt, c.endedAt, m.startedAt.value,
                m.endedAt.value)) {
          old = c;
        }
      }
    }
    final dirty = old?.ownerDirty.split(',').toSet() ?? const <String>{};
    Value<T> own<T>(String field, T v) =>
        dirty.contains(field) ? const Value.absent() : Value(v);
    // Голова мерила сама: её измерения вернее, пока она их не отдала. Кроме
    // случая, когда у неё оценка, а в облаке — остаток батареи.
    final keepMine = headUnit &&
        old != null &&
        (old.measuredDirty || !old.onServer) &&
        !(old.energySource == 'soc' && m.energySource.value == 'bms');
    final row = (keepMine ? const ChargesCompanion() : m).copyWith(
      clientUuid: Value(uuid),
      kindOwner: own('kind_owner', d['kind_owner'] as String?),
      pricePerKwh: own('price_per_kwh', _d(d['price_per_kwh'])),
      currency: own('currency', d['currency'] as String?),
      billedKwh: own('billed_kwh', _d(d['billed_kwh'])),
      place: own('place', d['place'] as String?),
      dismissed: own('dismissed', d['dismissed'] == true),
      onServer: const Value(true),
      measuredDirty: Value(keepMine),
    );
    if (old == null) {
      await _db.insertCharge(row);
    } else {
      await _db.updateCharge(old.id, row);
    }
    return true;
  }

  static double? _d(Object? v) => v is num ? v.toDouble() : null;

  static ChargesCompanion? _measured(Map<String, dynamic> d) {
    final s0 = _d(d['soc_start']), s1 = _d(d['soc_end']);
    final e = _d(d['energy_kwh']);
    final t0 = DateTime.tryParse('${d['started_at']}')?.toLocal();
    final t1 = DateTime.tryParse('${d['ended_at']}')?.toLocal();
    final src = d['energy_source'], kind = d['kind'];
    if (s0 == null || s1 == null || e == null || t0 == null || t1 == null) {
      return null;
    }
    if (src is! String || kind is! String) return null;
    return ChargesCompanion(
      startedAt: Value(t0),
      endedAt: Value(t1),
      timesExact: Value(d['times_exact'] == true),
      socStart: Value(s0),
      socEnd: Value(s1),
      energyKwh: Value(e),
      energySource: Value(src),
      kind: Value(kind),
      peakKw: Value(_d(d['peak_kw'])),
      odometerKm: Value(_d(d['odometer_km'])),
    );
  }

  // ── отправка ──

  static Map<String, dynamic> _measuredJson(Charge c) => {
        'started_at': c.startedAt.toUtc().toIso8601String(),
        'ended_at': c.endedAt.toUtc().toIso8601String(),
        'times_exact': c.timesExact,
        'soc_start': _r(c.socStart),
        'soc_end': _r(c.socEnd),
        'energy_kwh': _r(c.energyKwh),
        'energy_source': c.energySource,
        'kind': c.kind,
        'peak_kw': c.peakKw == null ? null : _r(c.peakKw!),
        'odometer_km': c.odometerKm == null ? null : _r(c.odometerKm!),
      };

  static double _r(double v) => (v * 100).round() / 100;

  static Map<String, dynamic> _ownerJson(Charge c) => {
        'kind_owner': c.kindOwner,
        'price_per_kwh': c.pricePerKwh,
        'currency': c.currency,
        'billed_kwh': c.billedKwh,
        'place': c.place,
        'dismissed': c.dismissed,
      };

  /// Пределы §3.13. Строка вне их валит всю пачку — такие не уходят.
  /// SOC сравнивается уже округлённым: конец обязан быть строго больше
  /// начала (климат на стоянке может съесть подзарядку).
  static bool _valid(Charge c) =>
      !c.endedAt.isBefore(c.startedAt) &&
      c.socStart >= 0 &&
      c.socStart <= 100 &&
      c.socEnd <= 100 &&
      _r(c.socEnd) > _r(c.socStart) &&
      c.energyKwh >= 0 &&
      c.energyKwh <= 200 &&
      (c.peakKw ?? 0) >= 0 &&
      (c.peakKw ?? 0) <= 500 &&
      (c.odometerKm ?? 0) >= 0 &&
      (c.odometerKm ?? 0) <= 2000000 &&
      (c.pricePerKwh ?? 0) >= 0 &&
      (c.pricePerKwh ?? 0) <= 100000 &&
      (c.billedKwh ?? 0) >= 0 &&
      (c.billedKwh ?? 0) <= 300 &&
      (c.currency?.length ?? 0) <= 8 &&
      (c.place?.length ?? 0) <= 80;

  /// Что отправить по записи; null — нечего. Голова шлёт новую запись
  /// целиком; телефон — только правки и только того, что сервер знает
  /// (иначе запись ждёт, пока голова её выгрузит).
  static Map<String, dynamic>? itemFor(Charge c, {required bool headUnit}) {
    final owner = _ownerJson(c);
    final dirty = c.ownerDirty.split(',').where(owner.containsKey);
    final item = <String, dynamic>{};
    if (headUnit && (c.measuredDirty || !c.onServer)) {
      item.addAll(_measuredJson(c));
    }
    if (headUnit && !c.onServer) {
      item.addAll({
        for (final e in owner.entries)
          if (e.value != null && e.value != false) e.key: e.value
      });
    }
    if (headUnit || c.onServer) {
      for (final f in dirty) {
        item[f] = owner[f];
      }
    }
    if (item.isEmpty) return null;
    return {'client_uuid': c.clientUuid, ...item};
  }

  Future<void> push({required bool headUnit}) async {
    final prefs = await SharedPreferences.getInstance();
    // Ни одного полного приёма: что сервер знает, неизвестно.
    if (prefs.getInt(cursorKey) == null) return;
    final todo = <(Charge, Map<String, dynamic>)>[];
    for (final c in await _db.getCharges()) {
      final item = itemFor(c, headUnit: headUnit);
      if (item == null) continue;
      if (!_valid(c)) {
        debugPrint('Charges: ${c.clientUuid} out of range — kept local');
        continue;
      }
      todo.add((c, item));
    }
    for (var off = 0; off < todo.length; off += _batch) {
      final part = todo.sublist(off, (off + _batch).clamp(0, todo.length));
      final resp = await _post({
        'items': [for (final (_, item) in part) item]
      });
      final unknown = {...?(resp['unknown'] as List?)?.whereType<String>()};
      await _db.transaction(() async {
        for (final (sent, item) in part) {
          final c = await _db.getCharge(sent.id);
          if (c == null) continue;
          await _db.updateCharge(
              c.id,
              unknown.contains(sent.clientUuid)
                  ? const ChargesCompanion(onServer: Value(false))
                  : _afterSent(c, sent, item));
        }
      });
      debugPrint('Charges: ${part.length} row(s) sent'
          '${unknown.isEmpty ? '' : ', unknown ${unknown.length}'}');
    }
  }

  /// Снять отметки только с того, что ушло и за время запроса не менялось.
  static ChargesCompanion _afterSent(
      Charge now, Charge sent, Map<String, dynamic> item) {
    final a = _ownerJson(now), b = _ownerJson(sent);
    final left = now.ownerDirty
        .split(',')
        .where((f) => f.isNotEmpty && !(item.containsKey(f) && a[f] == b[f]));
    final same = '${_measuredJson(now)}' == '${_measuredJson(sent)}';
    return ChargesCompanion(
      ownerDirty: Value(addOwnerDirty('', left)),
      onServer: const Value(true),
      measuredDirty: item.containsKey('energy_kwh') && same
          ? const Value(false)
          : const Value.absent(),
    );
  }
}
