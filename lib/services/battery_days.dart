/// v0.2.54+253 — ТАБЛИЦА ДНЕВНЫХ ИТОГОВ БАТАРЕИ.
///
/// Голова сводит замеры дня в одну строку (battery_day_calc.dart), телефон
/// получает строки из облака. Меньший итог больший не заменяет ни здесь,
/// ни на сервере: после переустановки или чистки по сроку день может быть
/// посчитан по остатку данных.
///
/// О HAL и облаке сервис не знает — только ответы колбэков (AA2).
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/battery_day_codec.dart';
import '../data/database.dart';
import 'battery_alerts.dart';
import 'battery_day_calc.dart';

class BatteryDaysService extends ChangeNotifier {
  BatteryDaysService(this._db, {required bool Function() canMeasure})
      : _canMeasure = canMeasure;

  final AppDatabase _db;

  /// Это голова: замеры есть только у неё.
  final bool Function() _canMeasure;

  static const Duration _firstDelay = Duration(minutes: 1);
  static const Duration _every = Duration(minutes: 5);

  /// 10 лет. По числу строк, а не по дате: часы головы бывают неверными,
  /// и дата из будущего стёрла бы всю историю.
  static const int keepDays = 3653;

  Timer? _timer;
  Future<bool>? _running;
  BatteryDayCalc _calc = BatteryDayCalc();
  int? _lastId;

  List<BatteryDay> _days = const [];

  /// Все дни, старые первыми.
  List<BatteryDay> get days => _days;

  /// Карточки, закрытые владельцем, — виды через запятую. Предупреждение
  /// прошло — закрытие забывается, и новое покажется снова.
  static const String hiddenKey = 'battery_alerts_hidden';
  Set<String> _hidden = const {};
  List<BatteryAlert> _alerts = const [];

  /// Действующие предупреждения, закрытые тоже (для экрана паспорта).
  List<BatteryAlert> get alerts => _alerts;

  /// Для карточки над экраном.
  List<BatteryAlert> get openAlerts => [
        for (final a in _alerts)
          if (!_hidden.contains(a.kind.name)) a
      ];

  Future<void> hideAlert(BatteryAlertKind kind) =>
      _saveHidden({..._hidden, kind.name});

  Future<void> _saveHidden(Set<String> v) async {
    _hidden = v;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(hiddenKey, (v.toList()..sort()).join(','));
  }

  Future<void> start() async {
    _timer ??= Timer(_firstDelay, () {
      unawaited(tick());
      _timer = Timer.periodic(_every, (_) => unawaited(tick()));
    });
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
      _hidden = {
        for (final k in (prefs.getString(hiddenKey) ?? '').split(','))
          if (k.isNotEmpty) k
      };
      _days = await _db.getBatteryDays();
      _alerts = batteryAlerts(_days);
      final still = {
        for (final a in _alerts)
          if (_hidden.contains(a.kind.name)) a.kind.name
      };
      if (still.length != _hidden.length) {
        await _saveHidden(still);
      } else {
        notifyListeners();
      }
    } catch (e) {
      debugPrint('BatteryDays: list not read — $e');
    }
  }

  /// Один проход. Повторный вызов во время прохода ждёт его же. Чистка
  /// замеров по сроку зовёт его перед собой; false — дни не сведены.
  Future<bool> tick() =>
      _running ??= _pass().whenComplete(() => _running = null);

  Future<bool> _pass() async {
    if (!_canMeasure()) return false;
    try {
      await _readNew();
      final n = await _store();
      if (n > 0) {
        debugPrint('BatteryDays: $n day(s) stored, current '
            '${_calc.currentDay}');
        await reload();
      }
      return true;
    } catch (e) {
      // Начать следующий проход заново: часть строк могла пройти мимо.
      _lastId = null;
      debugPrint('BatteryDays: pass failed — $e');
      return false;
    }
  }

  /// Первый проход жизни процесса начинает с первой строки одного из
  /// последних записанных дней ([BatteryDayCalc.kept]): прошлые закончены,
  /// а эти пересчитываются целиком. Дальше — только новые строки. Частями, чтобы между ними
  /// проходили записи живого потока.
  Future<void> _readNew() async {
    const step = 100000;
    final max = await _db.maxHalSampleId();
    var last = _lastId;
    // Импорт базы другой длины начал счёт заново.
    if (last == null || max < last) {
      _calc = BatteryDayCalc();
      final ids = [
        for (final d in await _db.getBatteryDays())
          if (d.firstId != null) d.firstId!
      ]..sort();
      last = ids.isEmpty || ids.last > max
          ? 0
          : ids[ids.length > BatteryDayCalc.kept
                  ? ids.length - BatteryDayCalc.kept
                  : 0] -
              1;
    }
    var from = last;
    while (from < max) {
      final upTo = from + step < max ? from + step : max;
      for (final r in await _db.halSignalsAfterId(from, kBatteryDaySignals,
          upToId: upTo)) {
        _calc.add(r);
      }
      from = upTo;
    }
    _lastId = max;
  }

  /// Дата, которой у замера быть не может: часы ещё не выставлены (1970).
  /// Часы, убежавшие вперёд, здесь не видны — «сейчас» врёт вместе с ними;
  /// такие дни находит [strayDays].
  static bool saneDay(String day, DateTime now) =>
      day.compareTo('2025-01-01') >= 0 &&
      day.compareTo(batteryDayKey(now.add(const Duration(days: 1)))) <= 0;

  /// Дни из будущего, оставшиеся после убежавших часов: после них записаны
  /// ещё два дня с меньшей датой. Одного мало — после пробуждения часы
  /// бывают и отставшими.
  static List<BatteryDay> strayDays(List<BatteryDay> days) => [
        for (final d in days)
          if (d.firstId != null &&
              days
                      .where((x) =>
                          (x.firstId ?? 0) > d.firstId! &&
                          x.day.compareTo(d.day) < 0)
                      .length >=
                  2)
            d
      ];

  static bool _same(BatteryDay old, BatteryDayTotals t) =>
      old.calcVersion == kBatteryCalcVersion &&
      old.samples == t.samples &&
      old.restSamples == t.restSamples &&
      old.restSpreadMv == t.restSpreadMv &&
      old.restSpreadMidMv == t.restSpreadMidMv &&
      old.restSpreadBySoc == encodeBySoc(t.restSpreadBySoc) &&
      old.batteryTempC == t.batteryTempC &&
      old.lowestCells == encodeCells(t.lowestCells) &&
      old.highestCells == encodeCells(t.highestCells) &&
      old.cellMinV == t.cellMinV &&
      old.cellMaxV == t.cellMaxV &&
      old.insulationMohm == t.insulationMohm &&
      old.insulationMinMohm == t.insulationMinMohm &&
      old.insulationSamples == t.insulationSamples &&
      old.odometerKm == t.odometerKm;

  Future<int> _store() async {
    var n = 0;
    for (final t in _calc.totals) {
      if (!saneDay(t.day, DateTime.now())) continue;
      final stored = await _db.transaction(() async {
        final old = await _db.getBatteryDay(t.day);
        if (old != null && t.samples < old.samples) return false;
        // Начало дня назад не теряется: с него следующий запуск продолжит.
        final was = old?.firstId;
        final firstId = was != null && was < t.firstId ? was : t.firstId;
        final c = BatteryDaysCompanion(
          day: Value(t.day),
          calcVersion: const Value(kBatteryCalcVersion),
          samples: Value(t.samples),
          restSamples: Value(t.restSamples),
          restSpreadMv: Value(t.restSpreadMv),
          restSpreadMidMv: Value(t.restSpreadMidMv),
          restSpreadBySoc: Value(encodeBySoc(t.restSpreadBySoc)),
          batteryTempC: Value(t.batteryTempC),
          lowestCells: Value(encodeCells(t.lowestCells)),
          highestCells: Value(encodeCells(t.highestCells)),
          cellMinV: Value(t.cellMinV),
          cellMaxV: Value(t.cellMaxV),
          insulationMohm: Value(t.insulationMohm),
          insulationMinMohm: Value(t.insulationMinMohm),
          insulationSamples: Value(t.insulationSamples),
          odometerKm: Value(t.odometerKm),
          firstId: Value(firstId),
        );
        final same = old != null && _same(old, t);
        if (same && was == firstId) return false;
        await _db.putBatteryDay(
            old?.id,
            // Отвергнутый сервером день изменился — предложить его снова.
            same
                ? c
                : c.copyWith(
                    dirty: const Value(true), rejected: const Value(false)));
        return !same;
      });
      if (stored) n++;
    }
    _calc.dropOld();
    if (n > 0) {
      await _db.trimBatteryDays(keepDays);
      for (final d in strayDays(await _db.getBatteryDays())) {
        await _db.deleteBatteryDay(d.id);
        debugPrint('BatteryDays: ${d.day} dropped, the clock was ahead');
      }
    }
    return n;
  }
}
