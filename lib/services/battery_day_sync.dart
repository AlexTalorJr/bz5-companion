/// v0.2.54+253 — ОБМЕН ДНЕВНЫМИ ИТОГАМИ БАТАРЕИ С ОБЛАКОМ (§3.14).
///
/// Ключ — машина и день, своего uuid у строки нет. Считает и шлёт только
/// голова; телефон и новая голова получают. Строка заменяется целиком и
/// только итогом с не меньшим числом отсчётов — одно правило здесь, в
/// расчёте (battery_days.dart) и на сервере.
///
/// Сетью владеет CloudSyncService, сюда он отдаёт два вызова.
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/battery_day_codec.dart';
import '../data/database.dart';

typedef BatteryDayPost = Future<Map<String, dynamic>> Function(
    Map<String, dynamic> body);

/// Страница приёма начиная с [since]; null — сервер сущности не знает.
typedef BatteryDayPull = Future<Map<String, dynamic>?> Function(int since);

class BatteryDaySync {
  BatteryDaySync(this._db,
      {required BatteryDayPost post, required BatteryDayPull pull})
      : _post = post,
        _pull = pull;

  final AppDatabase _db;
  final BatteryDayPost _post;
  final BatteryDayPull _pull;

  static const String cursorKey = 'cloud_battery_days_cursor';
  static const Duration pullEvery = Duration(hours: 1);

  /// Незаконченный день меняется каждые пять минут поездки.
  static const Duration currentEvery = Duration(hours: 1);
  static const int _batch = 200;

  Stopwatch? _sincePull;
  Stopwatch? _sinceCurrent;

  /// Из облака пришли строки — сервис перечитает список.
  void Function()? onApplied;

  /// Устройство сменило запись в облаке или владелец просил отправить всё
  /// заново. На телефоне ([phone]) дни из облака забываются: новая запись
  /// может быть другой машиной, а свою он получит снова.
  Future<void> reset({required bool phone}) async {
    _sincePull = null;
    _sinceCurrent = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(cursorKey);
      if (phone) await _db.dropCloudBatteryDays();
      await _db.markBatteryDaysUnsent();
    } catch (e) {
      debugPrint('BatteryDays: sync state not reset — $e');
    }
  }

  // ── приём ──

  Future<void> pull() async {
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
            raw['entity'] == 'battery_days' &&
            raw['deleted_at'] == null &&
            await _applySafely(raw['data'])) {
          applied++;
        }
      }
      final next = resp['next_since'];
      final more = resp['has_more'] == true && next is int && next > since;
      if (next is int && next > since) since = next;
      await prefs.setInt(cursorKey, since);
      if (!more) break;
    }
    _sincePull = Stopwatch()..start();
    if (applied > 0) {
      debugPrint('BatteryDays: $applied day(s) from cloud, cursor $since');
      onApplied?.call();
    }
  }

  static final RegExp _dayShape = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// Испорченная строка не должна остановить весь обмен.
  Future<bool> _applySafely(Object? d) async {
    try {
      return await _db.transaction(() => _apply(d));
    } on TypeError catch (e) {
      debugPrint('BatteryDays: row from cloud skipped — $e');
      return false;
    }
  }

  Future<bool> _apply(Object? d) async {
    if (d is! Map<String, dynamic>) return false;
    final day = d['day'], samples = d['samples'], ver = d['calc_version'];
    if (day is! String || !_dayShape.hasMatch(day)) return false;
    if (samples is! int || ver is! int) return false;
    final old = await _db.getBatteryDay(day);
    if (old != null && old.samples >= samples) return false;
    double? num_(String k) => (d[k] as num?)?.toDouble();
    String? json(String k) => d[k] == null ? null : jsonEncode(d[k]);
    await _db.putBatteryDay(
        old?.id,
        BatteryDaysCompanion(
          day: Value(day),
          calcVersion: Value(ver),
          samples: Value(samples),
          restSamples: Value((d['rest_samples'] as num?)?.toInt() ?? 0),
          restSpreadMv: Value(num_('rest_spread_mv')),
          restSpreadMidMv: Value(num_('rest_spread_mid_mv')),
          restSpreadBySoc: Value(json('rest_spread_by_soc')),
          batteryTempC: Value(num_('battery_temp_c')),
          lowestCells: Value(json('lowest_cells')),
          highestCells: Value(json('highest_cells')),
          cellMinV: Value(num_('cell_min_v')),
          cellMaxV: Value(num_('cell_max_v')),
          insulationMohm: Value(num_('insulation_mohm')),
          insulationMinMohm: Value(num_('insulation_min_mohm')),
          insulationSamples:
              Value((d['insulation_samples'] as num?)?.toInt() ?? 0),
          odometerKm: Value(num_('odometer_km')),
          dirty: const Value(false),
        ));
    return true;
  }

  // ── отправка ──

  static double? _r(double? v, int digits) =>
      v == null ? null : double.parse(v.toStringAsFixed(digits));

  /// Все поля, пустые — null: пропущенное поле стёрло бы прежнее значение.
  static Map<String, dynamic> itemFor(BatteryDay d) => {
        'day': d.day,
        'calc_version': d.calcVersion,
        'samples': d.samples,
        'rest_samples': d.restSamples,
        'rest_spread_mv': _r(d.restSpreadMv, 2),
        'rest_spread_mid_mv': _r(d.restSpreadMidMv, 2),
        'rest_spread_by_soc': [
          for (final (n, m) in d.bySoc) [n, _r(m, 2)]
        ],
        'battery_temp_c': _r(d.batteryTempC, 2),
        'lowest_cells': {
          for (final e in d.lowest.entries) '${e.key}': e.value
        },
        'highest_cells': {
          for (final e in d.highest.entries) '${e.key}': e.value
        },
        'cell_min_v': _r(d.cellMinV, 4),
        'cell_max_v': _r(d.cellMaxV, 4),
        'insulation_mohm': _r(d.insulationMohm, 3),
        'insulation_min_mohm': _r(d.insulationMinMohm, 3),
        'insulation_samples': d.insulationSamples,
        'odometer_km': _r(d.odometerKm, 1),
      };

  /// Пределы §3.14. Строка вне их валит всю пачку — такая не уходит.
  static bool _valid(BatteryDay d) {
    bool within(double? v, double a, double b) =>
        v == null || (v >= a && v <= b);
    final lo = d.cellMinV, hi = d.cellMaxV;
    return d.samples >= 1 &&
        d.restSamples >= 0 &&
        d.restSamples <= d.samples &&
        within(d.restSpreadMv, 0, 1000) &&
        within(d.restSpreadMidMv, 0, 1000) &&
        d.bySoc.every((p) => within(p.$2, 0, 1000)) &&
        within(d.batteryTempC, -60, 100) &&
        within(lo, 0, 5) &&
        within(hi, 0, 5) &&
        (lo == null || hi == null || lo <= hi) &&
        within(d.insulationMohm, 0, 1000) &&
        within(d.insulationMinMohm, 0, 1000) &&
        d.insulationSamples >= 0 &&
        within(d.odometerKm, 0, 2000000);
  }

  /// Законченные дни — сразу, последний — не чаще раза в [currentEvery].
  Future<void> push() async {
    final prefs = await SharedPreferences.getInstance();
    // Ни одного полного приёма: что сервер знает, неизвестно.
    if (prefs.getInt(cursorKey) == null) return;
    final all = await _db.getBatteryDays();
    if (all.isEmpty) return;
    // Незаконченный — записанный последним, а не с наибольшей датой.
    final current = all
        .reduce((a, b) => (b.firstId ?? 0) >= (a.firstId ?? 0) ? b : a)
        .day;
    final w = _sinceCurrent;
    final currentToo = w == null || w.elapsed >= currentEvery;
    final todo = <BatteryDay>[];
    for (final d in all) {
      if (!d.dirty || d.rejected || (d.day == current && !currentToo)) {
        continue;
      }
      if (!_valid(d)) {
        debugPrint('BatteryDays: ${d.day} out of range — kept local');
        continue;
      }
      todo.add(d);
    }
    for (var off = 0; off < todo.length; off += _batch) {
      final part = todo.sublist(off, (off + _batch).clamp(0, todo.length));
      final resp = await _post({
        'items': [for (final d in part) itemFor(d)]
      });
      final no = {
        ...?(resp['rejected_days'] as List?)?.whereType<String>()
      };
      await _db.transaction(() async {
        for (final sent in part) {
          final d = await _db.getBatteryDay(sent.day);
          // За время запроса день пересчитан — уйдёт в следующий раз.
          if (d == null || d != sent) continue;
          await _db.putBatteryDay(
              d.id,
              BatteryDaysCompanion(
                dirty: const Value(false),
                rejected: Value(no.contains(d.day)),
              ));
        }
      });
      if (part.any((d) => d.day == current)) {
        _sinceCurrent = Stopwatch()..start();
      }
      debugPrint('BatteryDays: ${part.length} day(s) sent'
          '${no.isEmpty ? '' : ', not accepted: ${no.join(', ')}'}');
    }
  }
}
