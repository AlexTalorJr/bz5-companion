// v0.2.23+222 — РАЗДЕЛЕНИЕ ЭНЕРГИИ ПОЕЗДКИ: движение / климат и подогрев /
// прочее. v0.2.31+230: модель v2 по току инвертора — движение / климат и
// бортовая сеть ([computeEnergySplitV2], [computeEnergySplitAuto]). v0.2.26+225: живое накопленное разделение открытой поездки
// ([EnergySplitService.live]) той же функцией, доли — [energySplitShares].
// v0.2.34+233: событийный счёт ([EventEnergyAccumulator], копит
// HalTelemetryService по каждому событию живого потока, суммы — в
// trips.extra под [EventEnergySums.extraKey]); раскладка v2 по нему —
// [computeEnergySplitEvents], выбор источника — [computeTripEnergySplit].
// Раскладка по hal_samples (3–4 с) — оценка `v2s`.
//
// Модель Друга 3 (05.11.2026, поездка 399), поправки к схеме согласованы
// 05.11. Коэффициенты — посекундная подгонка (сверка Друг 1 / Друг 3 05.11:
// первые 1.096 / 0.661 подгонялись по знаку окна и к посекундному
// разделению не применимы). После 3–5 поездок на +222 Друг 3 подгонит
// их совместно и пришлёт одну пару. Python-зеркало с самопроверками и прогоном по экспорту:
// tools/mirror_plus222_split.py — числа здесь и там обязаны совпадать.
//
// Считается ОДИН раз на поездку, после её закрытия, по hal_samples этой
// поездки. Единственное место решения — [EnergySplitService]: он один
// выбирает поездки, считает и пишет. Экран только показывает.
//
// Почему наблюдение за таблицей, а не вызов из точки закрытия: поездку
// закрывают пять разных путей (живой HAL, восстановление брошенной,
// фоновый журнал, OBD, импорт). Вызов из каждого был бы пятью местами
// одного решения; наблюдение ловит все, включая досчёт старых поездок
// при первом запуске.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database.dart';

/// Константы модели — в одном месте. Меняются патчем по пересчётам
/// Друга 3; при смене коэффициентов меняется и [version], и тогда пересчёт
/// с отправкой заново перезапишет облако (Друг 2, 05.11).
class EnergySplitModel {
  /// Модель v1: момент × обороты, база «прочего». Остаётся у поездок без
  /// тока инвертора (все поездки до +230).
  static const String version = 'v1';

  /// v0.2.31+230 — МОДЕЛЬ v2 (Друг 3, письмо 09.11). «Движение» = ∫V·I_инв,
  /// «климат и бортовая сеть» = ∫V·I_бат − ∫V·I_инв, «прочее» = 0. Каждая
  /// энергия интегрируется отдельно по своему току с удержанием последнего
  /// значения, вычитание — только в конце: покадровая разность токов
  /// шумит до −8.6 кВт. Порог и покрытие — те же, что у v1.
  ///
  /// v0.2.32+231 (Друг 3, письмо по +230; решение владельца 09.11):
  /// движение = тяга − рекуперация, может быть меньше нуля; части v2 НЕ
  /// масштабируются к energy_used_kwh — их сумма равна energy_pack_kwh.
  /// v1 не меняется. Ни одна поездка v2 до +231 на сервер не ушла.
  static const String versionV2 = 'v2';

  /// v0.2.34+233 — ОЦЕНКА. Та же раскладка v2, но по hal_samples, где
  /// каждый сигнал записан раз в 3–4 с: по экспорту 10.11 она нефизична
  /// (климат 45 %, рекуперация инвертора больше вала; Друг 3). Метку
  /// получают поездки без событийных сумм — до +233, фоновые без живого
  /// потока, с неполным покрытием сумм. С этого патча `v2` — только по
  /// событиям ([computeEnergySplitEvents]).
  static const String versionV2s = 'v2s';

  /// v0.2.34+233: у v2 и v2s две части («Движение», «Климат и бортовая
  /// сеть»), «прочего» нет. Одно место для карточки и живой строки.
  static bool twoParts(String? model) =>
      model == versionV2 || model == versionV2s;

  /// v0.2.38+237 — «ПРОЧЕЕ» = БОРТОВАЯ СЕТЬ 12 В (recon v0.10.160, Друг 3;
  /// название строки — решение владельца 24.11). Ток нагрузки 12 В на
  /// выходе DC-DC (`dcdc_load_current_a`, firehose 0x2C7, около 1 Гц)
  /// пересчитывается на сторону батареи: I × [board12RailV] /
  /// [dcdcEfficiency]. Точность ±15 % (оба числа — допущения Друга 3),
  /// поэтому строка идёт с пометкой «оценка». У событийной v2 «прочее»
  /// вычитается из «климата и бортовой сети»; в «климате» остаётся
  /// высоковольтная часть (компрессор, PTC). Сумма частей по-прежнему
  /// равна энергии батареи. Метка модели не меняется: поездки с «прочим»
  /// отличает само значение (> 0) и версия приложения.
  static const double board12RailV = 13.3;
  static const double dcdcEfficiency = 0.9;

  /// Мощность бортовой сети 12 В на стороне батареи, кВт.
  static double board12Kw(double currentA) =>
      currentA * board12RailV / dcdcEfficiency / 1000.0;

  /// Показывать ли строку «Прочее»: у v1 — всегда, у v2/v2s — когда в
  /// раскладке есть бортовая сеть 12 В. Одно место для карточки поездки и
  /// живой строки.
  static bool showsOther(String? model, double other) =>
      !twoParts(model) || other > 0;

  /// Ключ подписи климата: v1 — «Климат и подогрев»; v2 с «прочим» —
  /// «Климат» (подогревы сидений и руля ушли в «прочее»); v2 без него —
  /// «Климат и бортовая сеть».
  static String climateLabelKey(String? model, double other) =>
      !twoParts(model)
          ? 'trip.split_climate'
          : other > 0
              ? 'trip.split_climate_hv'
              : 'trip.split_climate_board';

  /// «Прочее» у v2 — оценка по току 12 В (пометка в подписи строки).
  static bool otherIsEstimate(String? model, double other) =>
      twoParts(model) && other > 0;
  static const double kTraction = 1.030;
  static const double kRegen = 0.835;
  static const double baseKw = 0.65;
  /// v0.2.30+229: 600 → 180 (решение владельца 07.11). Прогон зеркала по
  /// экспорту 07.11 без порога: у поездок до 5 мин (8 шт.) медианы
  /// движение 69 % / климат 14 %, 5–10 мин (12) — 66 / 22, длинных (33) —
  /// 67 / 20; покрытие 0.98–1.00; климат в ноль — 1 из 20 коротких.
  /// Модель посекундная, длинные окна ей не нужны; 10 минут были
  /// осторожным порогом исходной схемы, когда коротких данных не было.
  /// Коэффициенты те же — [version] не меняется. Живая строка на
  /// экране вождения подчиняется тому же порогу: «считается…» — 3 мин.
  static const int minTripSeconds = 180;
  static const double minCoverage = 0.8;

  /// v0.2.34+233: проверки событийной v2 (Друг 3, 10.11).
  static const double regenShaftK = 1.05;
  static const double regenShaftAbsKwh = 0.05;
  static const double boardLowKw = 0.2;
  static const double boardLowShare = 0.10;

  /// v0.2.42+241 (Друг 3, 29.11) — НАБОР ПРОВЕРОК ДЛЯ СУММ С ДВУХМИНУТНЫМИ
  /// ОКНАМИ (+238 и позже). Части бракуются, если итог бортовой сети за
  /// поездку меньше нуля (пак − (тяга − рекуперация инвертора)), если хоть
  /// одно окно ниже [boardWindowKw] или если минут ниже нуля не меньше
  /// [boardNegMinutes] и при этом больше [boardNegShare] учтённых минут.
  /// Правило «ниже [boardLowKw] больше [boardLowShare]» для них снято:
  /// минуты ниже 0.2 кВт остаются в extra только для статистики. Суммы до
  /// +238 проверяются прежним правилом целиком (окон и минут ниже нуля в
  /// них нет).
  static const int boardNegMinutes = 3;
  static const double boardNegShare = 0.10;

  /// v0.2.36+235 (Друг 3, 13.11): одиночная минута ниже [boardNegKw]
  /// бракует части (было −0.3); две минуты подряд ниже [boardRunKw] —
  /// тоже. Корпус 09.11 проходит: минимум 0.15 кВт.
  static const double boardNegKw = -0.5;
  static const double boardRunKw = -0.3;
  static const int boardRunMinutes = 2;

  /// v0.2.39+238 (Друг 3, 25.11): части бракуются, если хоть одно
  /// двухминутное скользящее окно бортовой сети ниже [boardWindowKw].
  /// Окно — две соседние учтённые минуты поездки, мощность по их общей
  /// энергии и общему покрытию. Одиночная минута ниже [boardNegKw] больше
  /// не бракует: она пишется в extra как шумовая (`min.noise`). Суммы,
  /// записанные до +238 (ключа `min.w2` нет), проверяются прежним
  /// правилом. Поездка 521 (одна минута −1.29 кВт) остаётся без раскладки:
  /// её суммы записаны до +238, значений по минутам нет.
  static const double boardWindowKw = -0.3;

  /// Сигналы модели. `pack_voltage_fine` предпочтительнее, `pack_voltage`
  /// — запасной. `motor_power` не годится: целые кВт, на стоянке 1–2 кВт;
  /// v0.2.34+233: и это мощность батареи, а не вала.
  static const List<String> signals = [
    'pack_voltage_fine',
    'pack_voltage',
    'pack_current',
    'motor_torque',
    'motor_rpm',
    // v0.2.31+230: ток инвертора, сигнал модели v2.
    'inverter_current',
  ];
}

/// v0.2.40+239 — УДЕРЖАНИЕ ТОКА 12 В ПО ПЕРИОДУ КАДРОВ. Одно правило для
/// сумм поездки ([EventEnergyAccumulator]) и для стоянки
/// (`HalTelemetryService.halBoard12Kw`).
///
/// Ток нагрузки DC-DC идёт в группе полей `gb_*`. На BZ5 кадр около 1 Гц,
/// на BZ3 раз в 30 с (экспорт BZ3 25.11: поездки 872, 874, 875 —
/// покрытие 12 В ровно 0.33 при прежнем удержании 10 с, «Прочее» не
/// показывалось). Значение держится полтора периода между кадрами, не
/// меньше [minMs] и не больше [maxMs]. Период — меньший из двух последних:
/// один долгий пропуск на BZ5 не растягивает удержание, а короткая серия
/// кадров по 1 Гц на BZ3 сужает его только на один период.
class Board12Hold {
  static const int minMs = 10000;
  static const int maxMs = 45000;

  int? _lastMs;
  int? _periodMs;
  int _holdMs = minMs;

  /// Текущее удержание, мс.
  int get holdMs => _holdMs;

  /// Кадр тока 12 В в момент [atMs] (часы вызывающего, монотонные).
  void frame(int atMs) {
    final last = _lastMs;
    if (last != null && atMs > last) {
      final p = atMs - last;
      final prev = _periodMs;
      _periodMs = p;
      final base = prev == null ? p : math.min(p, prev);
      _holdMs = (base * 3 ~/ 2).clamp(minMs, maxMs);
    }
    _lastMs = atMs;
  }

  /// Последний кадр ещё действует в момент [nowMs].
  bool fresh(int nowMs) {
    final last = _lastMs;
    return last != null && nowMs - last <= _holdMs;
  }

  void reset() {
    _lastMs = null;
    _periodMs = null;
    _holdMs = minMs;
  }
}

class EnergySplitResult {
  final double packKwh;
  final double coverage;
  final int coveredSeconds;
  final double? motionKwh;
  final double? climateKwh;
  final double? otherKwh;
  /// v0.2.31+230: какой моделью посчитано — [EnergySplitModel.version]
  /// или [EnergySplitModel.versionV2].
  final String model;
  /// v0.2.32+231: у v2 — тяга (∫V·I_инв при I > 0) и рекуперация
  /// (∫|V·I_инв| при I < 0), кВт·ч. Только для строки в app_log.
  final double? tractionKwh;
  final double? regenKwh;
  /// v0.2.34+233: у событийной v2 — какая проверка Друга 3 не прошла
  /// (`regen_above_shaft`, `board_minutes`); части тогда пусты. Только
  /// для строки в app_log.
  final String? rejected;
  /// v0.2.34+233: суммы, по которым посчитано (событийная v2), — для
  /// строки в app_log. null у v1 и v2s.
  final EventEnergySums? events;
  const EnergySplitResult(this.packKwh, this.coverage, this.coveredSeconds,
      this.motionKwh, this.climateKwh, this.otherKwh,
      {this.model = EnergySplitModel.version,
      this.tractionKwh,
      this.regenKwh,
      this.rejected,
      this.events});
  bool get hasSplit => motionKwh != null;
}

/// v0.2.26+225: доли трёх частей — ОДНО место для карточки истории и
/// живой строки на экране вождения, чтобы последнее живое число совпало
/// с карточкой. null — частей нет или их сумма не положительна.
({double motion, double climate, double other})? energySplitShares(
    double? motion, double? climate, double? other) {
  if (motion == null || climate == null || other == null) return null;
  final sum = motion + climate + other;
  if (sum <= 0) return null;
  return (motion: motion / sum, climate: climate / sum, other: other / sum);
}

/// v0.2.26+225: живое накопленное разделение открытой поездки.
/// v0.2.42+241: [shares] null — «считается…», только первые
/// [EnergySplitModel.minTripSeconds] поездки. Проверка не прошла или
/// частей нет позже — значения нет вовсе ([EnergySplitService.live] null),
/// строки нет (решение владельца 29.11, вариант Б3).
class LiveEnergySplit {
  final int tripId;
  final ({double motion, double climate, double other})? shares;
  /// v0.2.31+230: модель живого расчёта; у v2 строка «прочего» не нужна.
  final String model;
  const LiveEnergySplit(this.tripId, this.shares,
      {this.model = EnergySplitModel.version});
}

/// Чистая функция, зеркало `split()` в tools/mirror_plus222_split.py.
///
/// Шаг 1 с, удержание последнего значения каждого сигнала с его первого
/// сэмпла в поездке (на стоянке момент и обороты почти не шлют событий —
/// требование сэмпла в каждом окне выбросило бы именно стоянки). Сумма по
/// секундам равна сумме окон по 60 с; окна задают только зерно покрытия.
/// Остаток считается на уровне ПОЕЗДКИ: обрезка по окнам превращала бы шум
/// (±0.8 кВт на окно) в ложный климат.
EnergySplitResult computeEnergySplit(
  List<({DateTime ts, String name, double v})> points,
  DateTime start,
  DateTime end,
) {
  final startS = start.millisecondsSinceEpoch / 1000.0;
  final endS = end.millisecondsSinceEpoch / 1000.0;
  final last = <String, double>{};
  var i = 0;
  var covered = 0;
  var ePack = 0.0;
  var eMotion = 0.0;
  for (var s = startS.ceil(); s < endS; s++) {
    while (i < points.length &&
        points[i].ts.millisecondsSinceEpoch / 1000.0 <= s) {
      last[points[i].name] = points[i].v;
      i++;
    }
    final v = last['pack_voltage_fine'] ?? last['pack_voltage'];
    final cur = last['pack_current'];
    final tq = last['motor_torque'];
    final n = last['motor_rpm'];
    if (v == null || cur == null || tq == null || n == null) continue;
    covered++;
    final pPack = v * cur / 1000.0;
    final pMech = tq * n * 2 * math.pi / 60 / 1000.0;
    final motion = EnergySplitModel.kTraction * math.max(pMech, 0.0) +
        EnergySplitModel.kRegen * math.min(pMech, 0.0);
    ePack += pPack / 3600.0;
    eMotion += motion / 3600.0;
  }
  final dur = endS - startS;
  final cov = dur > 0 ? covered / dur : 0.0;
  if (dur < EnergySplitModel.minTripSeconds ||
      cov < EnergySplitModel.minCoverage ||
      ePack <= 0) {
    return EnergySplitResult(ePack, cov, covered, null, null, null);
  }
  final residual = ePack - eMotion;
  var other = EnergySplitModel.baseKw * covered / 3600.0;
  var climate = residual - other;
  if (climate < 0) {
    climate = 0;
    other = residual;
  }
  return EnergySplitResult(ePack, cov, covered, eMotion, climate, other);
}

/// v0.2.31+230 — МОДЕЛЬ v2, зеркало `split_v2()` в
/// tools/mirror_plus222_split.py. v0.2.34+233: по hal_samples это оценка —
/// метка [EnergySplitModel.versionV2s]; правило раскладки то же, что у
/// событийной v2.
///
/// Шаг 1 с, удержание последнего значения каждого сигнала с его первого
/// сэмпла, как у v1. ∫V·I_бат, тяга (∫V·I_инв при I > 0) и рекуперация
/// (∫|V·I_инв| при I < 0) копятся по отдельности; движение = тяга −
/// рекуперация, «климат и бортовая сеть» = ∫V·I_бат − движение — на уровне
/// поездки. v0.2.32+231: движение может быть меньше нуля (длинный спуск),
/// оно не обрезается. Если отрицателен климат (шум или поездка почти без
/// нагрузок), климат = 0, движение = вся энергия батареи. Сумма частей
/// всегда равна энергии батареи; «прочее» = 0.
EnergySplitResult computeEnergySplitV2(
  List<({DateTime ts, String name, double v})> points,
  DateTime start,
  DateTime end,
) {
  final startS = start.millisecondsSinceEpoch / 1000.0;
  final endS = end.millisecondsSinceEpoch / 1000.0;
  final last = <String, double>{};
  var i = 0;
  var covered = 0;
  var ePack = 0.0;
  var eTraction = 0.0;
  var eRegen = 0.0;
  for (var s = startS.ceil(); s < endS; s++) {
    while (i < points.length &&
        points[i].ts.millisecondsSinceEpoch / 1000.0 <= s) {
      last[points[i].name] = points[i].v;
      i++;
    }
    final v = last['pack_voltage_fine'] ?? last['pack_voltage'];
    final iBat = last['pack_current'];
    final iInv = last['inverter_current'];
    if (v == null || iBat == null || iInv == null) continue;
    covered++;
    ePack += v * iBat / 1000.0 / 3600.0;
    final pInv = v * iInv / 1000.0 / 3600.0;
    if (pInv > 0) {
      eTraction += pInv;
    } else {
      eRegen -= pInv;
    }
  }
  final dur = endS - startS;
  final cov = dur > 0 ? covered / dur : 0.0;
  if (dur < EnergySplitModel.minTripSeconds ||
      cov < EnergySplitModel.minCoverage ||
      ePack <= 0) {
    return EnergySplitResult(ePack, cov, covered, null, null, null,
        model: EnergySplitModel.versionV2s,
        tractionKwh: eTraction,
        regenKwh: eRegen);
  }
  var motion = eTraction - eRegen;
  var climate = ePack - motion;
  if (climate < 0) {
    climate = 0;
    motion = ePack;
  }
  return EnergySplitResult(ePack, cov, covered, motion, climate, 0.0,
      model: EnergySplitModel.versionV2s,
      tractionKwh: eTraction,
      regenKwh: eRegen);
}

/// v0.2.31+230: выбор модели по hal_samples. Есть в поездке хоть один
/// отсчёт тока инвертора — v2 (с +233 — оценка v2s), иначе v1 (поездки
/// до +230 и поездки, где поток Engine не пришёл). Над ним —
/// [computeTripEnergySplit].
EnergySplitResult computeEnergySplitAuto(
  List<({DateTime ts, String name, double v})> points,
  DateTime start,
  DateTime end,
) =>
    points.any((p) => p.name == 'inverter_current')
        ? checkSampleSplit(computeEnergySplitV2(points, start, end), points,
            start)
        : computeEnergySplit(points, start, end);

/// v0.2.35+234 — ПРОВЕРКА ОЦЕНКИ v2s. Те же проверки, что у событийной v2
/// ([energySplitCheck]), по суммам тех же отсчётов hal_samples через
/// [EventEnergyAccumulator] с пределом [EventEnergyAccumulator.sampleGapMs].
/// Не прошла — частей нет, пак, тяга и рекуперация остаются, причина — в
/// [EnergySplitResult.rejected] (строка EnergySplit в app_log).
EnergySplitResult checkSampleSplit(
  EnergySplitResult r,
  List<({DateTime ts, String name, double v})> points,
  DateTime start,
) {
  if (!r.hasSplit) return r;
  final acc = EventEnergyAccumulator(start.millisecondsSinceEpoch,
      maxGapMs: EventEnergyAccumulator.sampleGapMs);
  for (final p in points) {
    acc.add(p.name, p.v, p.ts.millisecondsSinceEpoch);
  }
  final why = energySplitCheck(acc.snapshot());
  if (why == null) return r;
  return EnergySplitResult(
      r.packKwh, r.coverage, r.coveredSeconds, null, null, null,
      model: r.model,
      tractionKwh: r.tractionKwh,
      regenKwh: r.regenKwh,
      rejected: why);
}

/// v0.2.34+233 — СОБЫТИЙНЫЕ СУММЫ ПОЕЗДКИ. Снимок [EventEnergyAccumulator],
/// неизменяемый: его кладёт HalTelemetryService в trips.extra (раз в минуту
/// и при закрытии) и в снимок последнего движения (закрытие по началу
/// зарядки). Ключ в extra — [extraKey]; остальные ключи extra не трогаются
/// (запись слиянием, AppDatabase.mergeTripExtra), сервер хранит extra
/// целиком (Друг 2).
class EventEnergySums {
  static const String extraKey = 'evE';
  static const int format = 1;

  /// Сигналы счёта; порядок задаёт индексы [counts].
  static const List<String> signals = [
    'pack_voltage_fine',
    'pack_voltage',
    'pack_current',
    'inverter_current',
    'motor_torque',
    'motor_rpm',
  ];

  final double packKwh;
  final double tractionKwh;
  final double regenKwh;
  final double shaftTractionKwh;
  final double shaftRegenKwh;
  final double coveredSeconds;
  final int negativeIntervals;
  final int gaps;
  final List<int> counts;
  final int minutes;
  final int minutesLow;
  final int minutesNegative;
  final double? minuteMinKw;

  /// v0.2.36+235: минут ниже [EnergySplitModel.boardRunKw] и самая длинная
  /// серия таких минут подряд (соседние минуты поездки, обе учтены).
  /// [negRunMax] null — суммы записаны до +235: тогда `neg` в extra
  /// считал минуты ниже −0.3, и проверка берёт прежнее правило.
  final int minutesBelowRun;
  final int? negRunMax;

  /// v0.2.39+238: двухминутных окон ниже [EnergySplitModel.boardWindowKw]
  /// и самое низкое окно. [windowsBelowRun] null — суммы записаны до
  /// +238, решает прежнее правило.
  final int? windowsBelowRun;
  final double? windowMinKw;

  /// v0.2.42+241: минут бортовой сети ниже нуля (правило Друга 3,
  /// [EnergySplitModel.boardNegMinutes]). С +241 — ключ `neg0` в extra; у
  /// сумм +238…+240 ключа нет, число берётся из поминутного ряда `pm`. null
  /// — суммы до +238: решает прежнее правило.
  final int? minutesBelowZero;

  /// v0.2.39+238: шумовые минуты (ниже [EnergySplitModel.boardNegKw]) —
  /// номера минут от начала поездки, не больше
  /// [EventEnergyAccumulator.noiseCap].
  final List<int> noiseMinutes;

  /// v0.2.39+238: бортовая сеть по минутам — (номер минуты, кВт, покрытие
  /// с), чтобы проверку можно было пересчитать по данным поездки. Не
  /// больше [EventEnergyAccumulator.perMinuteCap] минут.
  final List<(int, double, double)> perMinute;

  const EventEnergySums({
    required this.packKwh,
    required this.tractionKwh,
    required this.regenKwh,
    required this.shaftTractionKwh,
    required this.shaftRegenKwh,
    required this.coveredSeconds,
    required this.negativeIntervals,
    required this.gaps,
    required this.counts,
    required this.minutes,
    required this.minutesLow,
    required this.minutesNegative,
    required this.minuteMinKw,
    this.minutesBelowRun = 0,
    this.negRunMax = 0,
    this.minutesBelowZero,
    this.windowsBelowRun,
    this.windowMinKw,
    this.noiseMinutes = const [],
    this.perMinute = const [],
    this.batteryRegenKwh,
    this.firehose = const {},
    this.firehoseStatus,
    this.board12Kwh,
    this.board12CoveredSeconds = 0,
  });

  /// v0.2.38+237: энергия бортовой сети 12 В на стороне батареи за те же
  /// интервалы, что и остальные суммы, и время, на котором ток 12 В был
  /// свежим. null — тока 12 В в поездке не было (суммы до +237, BZ3,
  /// firehose недостоверен).
  final double? board12Kwh;
  final double board12CoveredSeconds;

  /// v0.2.35+234: рекуперация В БАТАРЕЮ — ∫V·I_бат при токе батареи < 0
  /// по тем же интервалам. Меньше рекуперации инвертора на бортовую сеть
  /// в эти секунды (Друг 3). null в суммах до +234.
  final double? batteryRegenKwh;

  /// v0.2.35+234: поля firehose за поездку — первое и последнее значение
  /// подтверждённых счётчиков ([firehoseTripFields]), только для сверки
  /// итога в app_log. Состояние сверки контрольных полей с HAL на момент
  /// снимка — [firehoseStatus] (`ok`, `unchecked`, `mismatch`).
  final Map<String, (double, double)> firehose;
  final String? firehoseStatus;

  /// Подтверждённые поля firehose, первое и последнее значение которых
  /// копится за поездку (recon FirehoseFieldTable, p158).
  static const List<String> firehoseTripFields = [
    'gb_cycle_discharge_kwh',
    'gb_cycle_regen_kwh',
    'gb_remaining_energy_kwh',
  ];

  /// Отношение рекуперации инвертора к рекуперации вала; null без вала.
  double? get regenRatio =>
      shaftRegenKwh > 0 ? regenKwh / shaftRegenKwh : null;

  static double _r(double v) => (v * 100000).roundToDouble() / 100000;

  Map<String, dynamic> toJson() => {
        'f': format,
        'pack': _r(packKwh),
        'trac': _r(tractionKwh),
        'regen': _r(regenKwh),
        'shTrac': _r(shaftTractionKwh),
        'shRegen': _r(shaftRegenKwh),
        'covS': _r(coveredSeconds),
        'neg': negativeIntervals,
        'gaps': gaps,
        'n': {
          for (var i = 0; i < signals.length; i++) signals[i]: counts[i],
        },
        'min': {
          'n': minutes,
          'low': minutesLow,
          'neg': minutesNegative,
          'neg3': minutesBelowRun,
          if (negRunMax != null) 'run': negRunMax,
          if (minuteMinKw != null) 'minKw': _r(minuteMinKw!),
          // +238: двухминутные окна, шумовые минуты, значения по минутам.
          if (windowsBelowRun != null) 'w2': windowsBelowRun,
          if (windowMinKw != null) 'w2min': _r(windowMinKw!),
          // +241: минуты ниже нуля.
          if (minutesBelowZero != null) 'neg0': minutesBelowZero,
          if (noiseMinutes.isNotEmpty) 'noise': noiseMinutes,
          if (perMinute.isNotEmpty)
            'pm': [
              for (final m in perMinute)
                [m.$1, (m.$2 * 1000).roundToDouble() / 1000, m.$3.round()],
            ],
        },
        if (batteryRegenKwh != null) 'regenBat': _r(batteryRegenKwh!),
        // +237: бортовая сеть 12 В и её покрытие, с.
        if (board12Kwh != null) 'b12': _r(board12Kwh!),
        if (board12Kwh != null) 'b12s': _r(board12CoveredSeconds),
        if (firehoseStatus != null || firehose.isNotEmpty)
          'fh': {
            if (firehoseStatus != null) 'st': firehoseStatus,
            for (final e in firehose.entries)
              e.key: [_r(e.value.$1), _r(e.value.$2)],
          },
      };

  /// Патч для AppDatabase.mergeTripExtra: версия блоба общая для всех
  /// писателей extra (`v: 1`), суммы — своим ключом.
  String toExtraPatch() =>
      jsonEncode({'v': 1, extraKey: toJson()});

  /// v0.2.42+241: минут ниже нуля в поминутном ряду `pm` (суммы
  /// +238…+240, ключа `neg0` в них нет).
  static int _belowZeroFromPm(Object? pm) {
    if (pm is! List) return 0;
    var n = 0;
    for (final x in pm) {
      if (x is List && x.length == 3 && x[1] is num && (x[1] as num) < 0) n++;
    }
    return n;
  }

  /// Суммы из extra поездки; null — ключа нет или он не читается.
  static EventEnergySums? fromExtra(String? extra) {
    if (extra == null || extra.isEmpty) return null;
    try {
      final obj = jsonDecode(extra);
      if (obj is! Map) return null;
      final m = obj[extraKey];
      if (m is! Map || m['f'] != format) return null;
      double d(Object? v) => v is num ? v.toDouble() : double.nan;
      int i(Object? v) => v is num ? v.toInt() : 0;
      final n = m['n'];
      final mn = m['min'];
      final r = EventEnergySums(
        packKwh: d(m['pack']),
        tractionKwh: d(m['trac']),
        regenKwh: d(m['regen']),
        shaftTractionKwh: d(m['shTrac']),
        shaftRegenKwh: d(m['shRegen']),
        coveredSeconds: d(m['covS']),
        negativeIntervals: i(m['neg']),
        gaps: i(m['gaps']),
        counts: [for (final s in signals) n is Map ? i(n[s]) : 0],
        minutes: mn is Map ? i(mn['n']) : 0,
        minutesLow: mn is Map ? i(mn['low']) : 0,
        minutesNegative: mn is Map ? i(mn['neg']) : 0,
        minuteMinKw: mn is Map && mn['minKw'] is num
            ? (mn['minKw'] as num).toDouble()
            : null,
        // До +235 ключей `run` и `neg3` нет, `neg` — минуты ниже −0.3.
        minutesBelowRun: mn is Map
            ? i(mn['run'] is num ? mn['neg3'] : mn['neg'])
            : 0,
        negRunMax: mn is Map && mn['run'] is num ? i(mn['run']) : null,
        // До +238 ключа `w2` нет: решает прежнее правило.
        windowsBelowRun: mn is Map && mn['w2'] is num ? i(mn['w2']) : null,
        windowMinKw: mn is Map && mn['w2min'] is num
            ? (mn['w2min'] as num).toDouble()
            : null,
        // +241: с +241 — ключ `neg0`; у сумм +238…+240 его нет, минуты
        // ниже нуля считаются по `pm`; до +238 (нет `w2`) — null.
        minutesBelowZero: mn is Map && mn['neg0'] is num
            ? i(mn['neg0'])
            : mn is Map && mn['w2'] is num
                ? _belowZeroFromPm(mn['pm'])
                : null,
        noiseMinutes: [
          if (mn is Map && mn['noise'] is List)
            for (final x in mn['noise'] as List)
              if (x is num) x.toInt(),
        ],
        perMinute: [
          if (mn is Map && mn['pm'] is List)
            for (final x in mn['pm'] as List)
              if (x is List &&
                  x.length == 3 &&
                  x[0] is num &&
                  x[1] is num &&
                  x[2] is num)
                (
                  (x[0] as num).toInt(),
                  (x[1] as num).toDouble(),
                  (x[2] as num).toDouble()
                ),
        ],
        batteryRegenKwh:
            m['regenBat'] is num ? (m['regenBat'] as num).toDouble() : null,
        board12Kwh: m['b12'] is num ? (m['b12'] as num).toDouble() : null,
        board12CoveredSeconds:
            m['b12s'] is num ? (m['b12s'] as num).toDouble() : 0,
        firehose: {
          if (m['fh'] is Map)
            for (final e in (m['fh'] as Map).entries)
              if (e.value is List &&
                  (e.value as List).length == 2 &&
                  (e.value as List)[0] is num &&
                  (e.value as List)[1] is num)
                e.key as String: (
                  ((e.value as List)[0] as num).toDouble(),
                  ((e.value as List)[1] as num).toDouble()
                ),
        },
        firehoseStatus: m['fh'] is Map && (m['fh'] as Map)['st'] is String
            ? (m['fh'] as Map)['st'] as String
            : null,
      );
      final core = [
        r.packKwh,
        r.tractionKwh,
        r.regenKwh,
        r.shaftTractionKwh,
        r.shaftRegenKwh,
        r.coveredSeconds,
      ];
      return core.any((x) => x.isNaN) ? null : r;
    } catch (_) {
      return null;
    }
  }
}

/// v0.2.34+233 — СОБЫТИЙНЫЙ СЧЁТ ЭНЕРГИИ, зеркало `Acc` в
/// tools/mirror_plus233_events.py (там же правило и эталон корпуса).
///
/// Время события — метка HAL (мс), а не приход пачки. Интервал — между
/// соседними событиями ЛЮБОГО сигнала счёта; по нему интегрируются
/// значения, которые держались ДО нового события. Значение не протухает
/// (поток шлёт по изменению). Интервал больше [gapMs] не считается и
/// считается разрывом; отрицательный не считается и считается отдельно;
/// часы при этом назад не идут. Покрытие — время, где известны V и оба
/// тока. Бортовая сеть по минутам поездки = (E_пак − E_инв) / покрытое
/// время минуты; минута учитывается от [minuteMinMs] покрытия.
class EventEnergyAccumulator {
  EventEnergyAccumulator(this.startMs, {this.maxGapMs = gapMs});

  /// v0.2.35+234: предел интервала. Для живого потока — [gapMs]; для
  /// проверки оценки по hal_samples (каждый сигнал раз в 3–4 с, интервалы
  /// между соседними строками до ~6 с) — [sampleGapMs].
  final int maxGapMs;

  /// Начало поездки (мс) — отсчёт минут.
  final int startMs;
  static const int gapMs = 5000;
  static const int sampleGapMs = 10000;
  static const int minuteMinMs = 30000;

  final Map<String, double> _last = {};
  int? _tPrev;
  double _pack = 0;
  double _trac = 0;
  double _regen = 0;
  double _regenBat = 0;
  final Map<String, double> _fhFirst = {};
  final Map<String, double> _fhLast = {};

  /// v0.2.35+234: состояние сверки firehose с HAL; ставит
  /// HalTelemetryService при каждой смене и в начале поездки.
  String? firehoseStatus;

  /// v0.2.35+234: значение подтверждённого поля firehose — первое и
  /// последнее за поездку. Другие имена не копятся.
  void addFirehose(String name, double value) {
    if (!EventEnergySums.firehoseTripFields.contains(name)) return;
    _fhFirst.putIfAbsent(name, () => value);
    _fhLast[name] = value;
  }

  // ── v0.2.38+237: бортовая сеть 12 В ──
  //
  // Ток 12 В приходит из firehose без метки HAL, поэтому его время — часы
  // самого счёта: метка последнего события HAL на момент прихода. Значение
  // держится между кадрами по правилу [Board12Hold] (+239: по периоду
  // кадров, BZ3 — раз в 30 с); старше — интервал в «прочее» не идёт и в
  // покрытие 12 В не попадает.
  final Board12Hold _b12Hold = Board12Hold();
  double? _b12A;
  double _b12 = 0;
  int _b12CovMs = 0;
  bool _b12Seen = false;

  /// Кадр тока нагрузки 12 В, А.
  void addBoard12(double currentA) {
    _b12A = currentA;
    final t = _tPrev;
    if (t != null) _b12Hold.frame(t);
    _b12Seen = true;
  }

  /// Firehose стал недостоверным: ток 12 В больше не держится.
  void clearBoard12() {
    _b12A = null;
    _b12Hold.reset();
  }
  double _shTrac = 0;
  double _shRegen = 0;
  int _covMs = 0;
  int _neg = 0;
  int _gaps = 0;
  final List<int> _counts = List<int>.filled(EventEnergySums.signals.length, 0);
  int _mIdx = -1;
  double _mE = 0;
  int _mCov = 0;
  int _minutes = 0;
  int _mLow = 0;
  int _mNeg = 0;
  double? _mMin;
  // v0.2.36+235: минуты ниже boardRunKw и серии подряд.
  int _mNeg3 = 0;
  // v0.2.42+241: минуты ниже нуля (правило Друга 3, 29.11).
  int _mNeg0 = 0;
  int _runLen = 0;
  int _runLastIdx = -2;
  int _runMax = 0;

  // v0.2.39+238: двухминутные окна, шумовые минуты, значения по минутам.
  static const int perMinuteCap = 720;
  static const int noiseCap = 60;
  final List<(int, double, double)> _perMinute = [];
  final List<int> _noise = [];
  int _wPrevIdx = -2;
  double _wPrevE = 0;
  int _wPrevCov = 0;
  int _w2 = 0;
  double? _w2Min;

  /// Закрытых шумовых минут; сервис по росту сбрасывает буфер сырых
  /// событий ([EnergyEventRing]).
  int get closedNoiseMinutes => _mNeg;
  int? lastNoiseMinute;
  double? lastNoiseKw;

  /// Метка HAL последнего события счёта, мс.
  int? get lastTsMs => _tPrev;

  /// Окно из минуты [idx] и предыдущей учтённой, если она соседняя.
  static double? _windowKw(
          int prevIdx, double prevE, int prevCov, int idx, double e, int cov) =>
      prevIdx == idx - 1 ? (prevE + e) / ((prevCov + cov) / 3600000.0) : null;

  void add(String name, double value, int tsMs) {
    final ci = EventEnergySums.signals.indexOf(name);
    if (ci < 0) return;
    _counts[ci]++;
    final tp = _tPrev;
    if (tp != null) {
      final dt = tsMs - tp;
      if (dt < 0) {
        _neg++;
      } else if (dt > maxGapMs) {
        _gaps++;
      } else if (dt > 0) {
        _integrate(tp, dt);
      }
    }
    if (tp == null || tsMs >= tp) _tPrev = tsMs;
    _last[name] = value;
  }

  void _integrate(int tp, int dt) {
    final h = dt / 3600000.0;
    final v = _last['pack_voltage_fine'] ?? _last['pack_voltage'];
    final ib = _last['pack_current'];
    final ii = _last['inverter_current'];
    if (v != null && ib != null && ii != null) {
      _covMs += dt;
      final pb = v * ib / 1000.0;
      final pi = v * ii / 1000.0;
      _pack += pb * h;
      if (pb < 0) _regenBat -= pb * h;
      // +237: бортовая сеть 12 В — на тех же покрытых интервалах.
      final ba = _b12A;
      if (ba != null && _b12Hold.fresh(tp)) {
        _b12 += EnergySplitModel.board12Kw(ba) * h;
        _b12CovMs += dt;
      }
      if (pi > 0) {
        _trac += pi * h;
      } else {
        _regen -= pi * h;
      }
      final idx = math.max(0, tp - startMs) ~/ 60000;
      if (idx != _mIdx) {
        if (_mIdx >= 0) {
          final kw = _minuteKw(_mE, _mCov);
          if (kw != null) {
            _minutes++;
            if (kw < EnergySplitModel.boardLowKw) _mLow++;
            if (kw < EnergySplitModel.boardNegKw) _mNeg++;
            if (kw < 0) _mNeg0++;
            _mMin = _mMin == null ? kw : math.min(_mMin!, kw);
            if (kw < EnergySplitModel.boardRunKw) {
              _mNeg3++;
              _runLen = _runLastIdx == _mIdx - 1 ? _runLen + 1 : 1;
              _runLastIdx = _mIdx;
              _runMax = math.max(_runMax, _runLen);
            }
            // +238: окно с предыдущей учтённой минутой, шум, значение.
            final w = _windowKw(_wPrevIdx, _wPrevE, _wPrevCov, _mIdx, _mE, _mCov);
            if (w != null) {
              if (w < EnergySplitModel.boardWindowKw) _w2++;
              _w2Min = _w2Min == null ? w : math.min(_w2Min!, w);
            }
            _wPrevIdx = _mIdx;
            _wPrevE = _mE;
            _wPrevCov = _mCov;
            if (kw < EnergySplitModel.boardNegKw) {
              if (_noise.length < noiseCap) _noise.add(_mIdx);
              lastNoiseMinute = _mIdx;
              lastNoiseKw = kw;
            }
            if (_perMinute.length < perMinuteCap) {
              _perMinute.add((_mIdx, kw, _mCov / 1000.0));
            }
          }
        }
        _mIdx = idx;
        _mE = 0;
        _mCov = 0;
      }
      _mE += (pb - pi) * h;
      _mCov += dt;
    }
    final tq = _last['motor_torque'];
    final n = _last['motor_rpm'];
    if (tq != null && n != null) {
      final ps = tq * n * 2 * math.pi / 60 / 1000.0;
      if (ps > 0) {
        _shTrac += ps * h;
      } else {
        _shRegen -= ps * h;
      }
    }
  }

  static double? _minuteKw(double e, int covMs) =>
      covMs < minuteMinMs ? null : e / (covMs / 3600000.0);

  /// Снимок. Открытая минута учитывается так же, как закрытая, если
  /// покрыта от [minuteMinMs]; само накопление не меняется.
  EventEnergySums snapshot() {
    var minutes = _minutes;
    var low = _mLow;
    var neg = _mNeg;
    var mn = _mMin;
    var neg3 = _mNeg3;
    var neg0 = _mNeg0;
    var runMax = _runMax;
    var w2 = _w2;
    var w2Min = _w2Min;
    final noise = List<int>.of(_noise);
    final perMinute = List<(int, double, double)>.of(_perMinute);
    if (_mIdx >= 0) {
      final kw = _minuteKw(_mE, _mCov);
      if (kw != null) {
        minutes++;
        if (kw < EnergySplitModel.boardLowKw) low++;
        if (kw < EnergySplitModel.boardNegKw) neg++;
        if (kw < 0) neg0++;
        mn = mn == null ? kw : math.min(mn, kw);
        if (kw < EnergySplitModel.boardRunKw) {
          neg3++;
          final run = _runLastIdx == _mIdx - 1 ? _runLen + 1 : 1;
          runMax = math.max(runMax, run);
        }
        final w = _windowKw(_wPrevIdx, _wPrevE, _wPrevCov, _mIdx, _mE, _mCov);
        if (w != null) {
          if (w < EnergySplitModel.boardWindowKw) w2++;
          w2Min = w2Min == null ? w : math.min(w2Min, w);
        }
        if (kw < EnergySplitModel.boardNegKw && noise.length < noiseCap) {
          noise.add(_mIdx);
        }
        if (perMinute.length < perMinuteCap) {
          perMinute.add((_mIdx, kw, _mCov / 1000.0));
        }
      }
    }
    return EventEnergySums(
      packKwh: _pack,
      tractionKwh: _trac,
      regenKwh: _regen,
      batteryRegenKwh: _regenBat,
      firehose: {
        for (final k in _fhFirst.keys) k: (_fhFirst[k]!, _fhLast[k]!),
      },
      firehoseStatus: firehoseStatus,
      shaftTractionKwh: _shTrac,
      shaftRegenKwh: _shRegen,
      coveredSeconds: _covMs / 1000.0,
      negativeIntervals: _neg,
      gaps: _gaps,
      counts: List<int>.unmodifiable(_counts),
      minutes: minutes,
      minutesLow: low,
      minutesNegative: neg,
      minuteMinKw: mn,
      minutesBelowRun: neg3,
      minutesBelowZero: neg0,
      negRunMax: runMax,
      windowsBelowRun: w2,
      windowMinKw: w2Min,
      noiseMinutes: List<int>.unmodifiable(noise),
      perMinute: List<(int, double, double)>.unmodifiable(perMinute),
      board12Kwh: _b12Seen ? _b12 : null,
      board12CoveredSeconds: _b12CovMs / 1000.0,
    );
  }
}

/// v0.2.39+238 — БУФЕР СЫРЫХ СОБЫТИЙ ТОКОВ И НАПРЯЖЕНИЯ (просьба Друга 3,
/// 25.11). Последние [spanMs] по меткам HAL; когда минута бортовой сети
/// уходит ниже [EnergySplitModel.boardNegKw], сервис один раз за поездку
/// сбрасывает буфер в файл экспорта (energy_dumps/), чтобы шумовую минуту
/// можно было разобрать по событиям. Ток 12 В идёт с меткой последнего
/// события HAL — своей у него нет. [maxEntries] ограничивает память при
/// любом темпе потока.
class EnergyEventRing {
  static const int spanMs = 90000;
  static const int maxEntries = 20000;
  static const Set<String> names = {
    'pack_voltage_fine',
    'pack_voltage',
    'pack_current',
    'inverter_current',
    'dcdc_load_current_a',
  };

  final ListQueue<(int, String, double)> _q = ListQueue();

  int get length => _q.length;

  void add(int tsMs, String name, double v) {
    if (!names.contains(name)) return;
    _q.addLast((tsMs, name, v));
    while (_q.length > maxEntries ||
        (_q.isNotEmpty && _q.first.$1 < tsMs - spanMs)) {
      _q.removeFirst();
    }
  }

  void clear() => _q.clear();

  /// CSV: строка заголовка с `#`, затем `ts_ms,name,value`.
  String toCsv(String header) {
    final b = StringBuffer()
      ..writeln(header)
      ..writeln('ts_ms,name,value');
    for (final e in _q) {
      b.writeln('${e.$1},${e.$2},${e.$3}');
    }
    return b.toString();
  }
}

/// v0.2.35+234 — ПРОВЕРКИ ДРУГА 3, ОДНО МЕСТО для событийной v2 и для
/// оценки v2s по hal_samples. null — проверки пройдены, иначе причина.
///
/// Первая для всех сумм: рекуперация инвертора не больше вала ×
/// [EnergySplitModel.regenShaftK] + [EnergySplitModel.regenShaftAbsKwh]
/// (`regen_above_shaft`).
///
/// v0.2.42+241 (Друг 3, 29.11), суммы с двухминутными окнами (+238 и
/// позже): итог бортовой сети за поездку меньше нуля (`board_total`), хоть
/// одно окно ниже [EnergySplitModel.boardWindowKw] (`board_window`), минут
/// ниже нуля не меньше [EnergySplitModel.boardNegMinutes] и больше
/// [EnergySplitModel.boardNegShare] учтённых (`board_negative_minutes`).
/// Одиночная минута ниже [EnergySplitModel.boardNegKw] не бракует — она
/// шумовая (`min.noise`); минуты между 0 и 0.2 кВт не бракуют.
///
/// Суммы до +238 (`w2` нет) — прежнее правило целиком (`board_minutes`):
/// минут ниже [EnergySplitModel.boardLowKw] не больше
/// [EnergySplitModel.boardLowShare], ни одной ниже
/// [EnergySplitModel.boardNegKw] и не две подряд ниже
/// [EnergySplitModel.boardRunKw] (+235); до +235 ([negRunMax] null) — ни
/// одной ниже −0.3.
String? energySplitCheck(EventEnergySums s) {
  if (s.regenKwh >
      s.shaftRegenKwh * EnergySplitModel.regenShaftK +
          EnergySplitModel.regenShaftAbsKwh) {
    return 'regen_above_shaft';
  }
  final w2 = s.windowsBelowRun;
  if (w2 == null) {
    final run = s.negRunMax;
    final bad = run == null
        ? s.minutesBelowRun > 0
        : s.minutesNegative > 0 || run >= EnergySplitModel.boardRunMinutes;
    if (s.minutes > 0 &&
        (s.minutesLow > EnergySplitModel.boardLowShare * s.minutes || bad)) {
      return 'board_minutes';
    }
    return null;
  }
  if (s.packKwh - (s.tractionKwh - s.regenKwh) < 0) return 'board_total';
  if (w2 > 0) return 'board_window';
  final neg0 = s.minutesBelowZero ?? 0;
  if (neg0 >= EnergySplitModel.boardNegMinutes &&
      neg0 > EnergySplitModel.boardNegShare * s.minutes) {
    return 'board_negative_minutes';
  }
  return null;
}

/// v0.2.35+234 — ПОКРЫВАЮТ ЛИ СУММЫ ПОЕЗДКУ. v0.2.42+241: правило
/// осталось только для рекуперации поездки (HalTelemetryService): это итог
/// за всю поездку, и суммы, покрывшие её часть, занизили бы его. Берутся,
/// если покрыто не меньше [EnergySplitModel.minCoverage] времени поездки.
/// Раскладка ([computeEnergySplitEvents]) им больше не пользуется: доли
/// считаются по покрытой части при любом покрытии (решение владельца 29.11,
/// вариант А).
bool eventSumsCoverTrip(EventEnergySums s, DateTime start, DateTime end) {
  final dur = end.difference(start).inMilliseconds / 1000.0;
  if (dur <= 0) return false;
  return math.min(1.0, s.coveredSeconds / dur) >= EnergySplitModel.minCoverage;
}

/// v0.2.34+233 — РАСКЛАДКА v2 ПО СОБЫТИЙНЫМ СУММАМ, зеркало
/// `split_events()` в tools/mirror_plus233_events.py.
///
/// v0.2.42+241 (решение владельца 29.11, вариант А): суммы берутся при
/// любом покрытии, если набрали не меньше [EnergySplitModel.minTripSeconds]
/// покрытого времени; иначе частей нет (оценки по hal_samples для поездки
/// с суммами больше нет). Части относятся к покрытой части поездки, их
/// сумма равна паку сумм (energy_pack_kwh), покрытие пишется в
/// energy_split_coverage. Подхваченные на ходу поездки (#501, #506 на BZ5)
/// получают части по своему покрытию.
///
/// Движение = тяга − рекуперация инвертора, климат = пак − движение, без
/// масштаба. У сумм до +238 отрицательный климат обрезается в 0 (движение
/// = пак); у новых такая поездка бракуется проверкой `board_total`.
/// v0.2.38+237: «прочее» = бортовая сеть 12 В
/// ([EventEnergySums.board12Kwh]), если ток 12 В покрывает не меньше
/// [EnergySplitModel.minCoverage] покрытого времени; оно вычитается из
/// климата и не может быть больше него. Проверки — [energySplitCheck]; не
/// прошла — частей нет, пак остаётся, причина в [EnergySplitResult.rejected].
EnergySplitResult computeEnergySplitEvents(
    EventEnergySums s, DateTime start, DateTime end) {
  final dur = end.difference(start).inMilliseconds / 1000.0;
  final cov = dur > 0 ? math.min(1.0, s.coveredSeconds / dur) : 0.0;
  final covered = s.coveredSeconds.round();
  EnergySplitResult partless([String? why]) => EnergySplitResult(
      s.packKwh, cov, covered, null, null, null,
      model: EnergySplitModel.versionV2,
      tractionKwh: s.tractionKwh,
      regenKwh: s.regenKwh,
      rejected: why,
      events: s);
  // Длительность поездки — тоже не меньше порога: у брошенной поездки,
  // закрытой с неверным концом (BZ3 #875: 1 с при суммах за 3 минуты),
  // суммы поездке не соответствуют.
  if (dur < EnergySplitModel.minTripSeconds ||
      s.coveredSeconds < EnergySplitModel.minTripSeconds ||
      s.packKwh <= 0) {
    return partless();
  }
  final why = energySplitCheck(s);
  if (why != null) return partless(why);
  var motion = s.tractionKwh - s.regenKwh;
  var climate = s.packKwh - motion;
  if (climate < 0) {
    climate = 0;
    motion = s.packKwh;
  }
  final other = board12Share(s, climate);
  climate -= other;
  return EnergySplitResult(s.packKwh, cov, covered, motion, climate, other,
      model: EnergySplitModel.versionV2,
      tractionKwh: s.tractionKwh,
      regenKwh: s.regenKwh,
      events: s);
}

/// v0.2.38+237: сколько из [climate] («климат и бортовая сеть», кВт·ч)
/// приходится на бортовую сеть 12 В. 0 — тока 12 В нет или он покрывает
/// меньше [EnergySplitModel.minCoverage] покрытого времени сумм.
double board12Share(EventEnergySums s, double climate) {
  final b = s.board12Kwh;
  if (b == null || b <= 0 || climate <= 0 || s.coveredSeconds <= 0) return 0;
  if (s.board12CoveredSeconds / s.coveredSeconds <
      EnergySplitModel.minCoverage) {
    return 0;
  }
  return math.min(b, climate);
}

/// v0.2.34+233 — ВЫБОР ИСТОЧНИКА, ОДНО место для расчёта после закрытия и
/// живой строки. v0.2.42+241: есть событийные суммы — v2 по ним при любом
/// покрытии ([computeEnergySplitEvents]); по hal_samples
/// ([computeEnergySplitAuto]: v2s или v1) — только поездки без сумм.
EnergySplitResult computeTripEnergySplit(
  EventEnergySums? events,
  List<({DateTime ts, String name, double v})> points,
  DateTime start,
  DateTime end,
) =>
    events != null
        ? computeEnergySplitEvents(events, start, end)
        : computeEnergySplitAuto(points, start, end);

class EnergySplitService {
  EnergySplitService(this._db);
  final AppDatabase _db;

  /// Поездки, получившие разделение, — CloudSyncService.requeueTrips
  /// (проводка в main.dart). Уже отправленная без разделения поездка
  /// уйдёт ещё раз; сервер обновит строку по client_uuid (Друг 2, §3).
  ///
  /// v0.2.30+229: сюда идёт КАЖДАЯ поездка, которой записалась модель, а
  /// не только получившая части. Короткая поездка получает модель, пак и
  /// покрытие без частей; раньше она повторно не уходила, и если отправка
  /// успевала до расчёта, сервер этих полей не видел (1201–1204, Друг 2
  /// 07.11 §5). Модель без частей ничего на сервере не стирает: частей у
  /// такой поездки там нет — их считает только эта голова.
  void Function(List<int> tripIds)? onTripsSplit;

  /// v0.2.30+229: разовый пересчёт поездок с моделью без частей под
  /// новый порог (см. [_recomputePartless]). Ключ привязан к базе —
  /// ImportService снимает его при импорте архива.
  static const String recomputeKey = 'energy_split_recompute_229';

  /// v0.2.34+233: разовая перемаркировка `v2` без событийных сумм в `v2s`
  /// (см. [_relabelSampleV2]). Привязан к базе, как [recomputeKey].
  static const String relabelKey = 'energy_split_v2s_233';

  /// v0.2.35+234: разовая перепроверка v2s с частями (см.
  /// [_recheckSampleSplits]). Привязан к базе.
  static const String recheckKey = 'energy_split_v2s_checks_234';

  StreamSubscription<List<Trip>>? _sub;
  bool _busy = false;
  bool _again = false;

  /// v0.2.26+225: живое разделение открытой поездки для TripMetricsPanel.
  /// null — открытой поездки нет или у неё нет данных HAL (строка
  /// скрыта). Считает та же [computeEnergySplit] по тем же сигналам
  /// hal_samples поездки от начала до сейчас, а не по живому потоку.
  /// Последнее живое число почти совпадает с карточкой истории: живое
  /// посчитано до последнего такта, карточка — до endedAt, разница —
  /// меньше минуты в конце поездки.
  final ValueNotifier<LiveEnergySplit?> live = ValueNotifier(null);

  /// v0.2.42+241: событийные суммы открытой поездки из живого счёта
  /// HalTelemetryService (проводка в main.dart, AA2: колбэк, не класс).
  /// null у колбэка или в ответе — суммы из extra поездки.
  EventEnergySums? Function(int tripId)? liveSums;
  static const Duration liveInterval = Duration(minutes: 1);
  Timer? _liveTimer;
  bool _liveBusy = false;

  /// v0.2.26+225: точки открытой поездки в памяти. Первый такт по поездке
  /// читает её строки один раз (как расчёт при закрытии в +222), дальше
  /// раз в минуту дочитываются только строки с id в (_liveMaxId, max id] —
  /// диапазон по первичному ключу. Граница — max id на начало такта, и
  /// [_liveMaxId] сдвигается до неё всегда, даже если подходящих строк не
  /// было: иначе поездка без сигналов модели читала бы таблицу с нуля
  /// каждую минуту. Чтение всей таблицы каждую минуту держало бы
  /// единственное соединение Drift, и запись HAL ждала бы. Память живёт
  /// одну поездку: смена поездки или её конец — сброс.
  int? _liveTripId;
  int _liveMaxId = 0;
  final List<({DateTime ts, String name, double v})> _livePts = [];

  void _liveReset([int? tripId]) {
    _liveTripId = tripId;
    _liveMaxId = 0;
    _livePts.clear();
  }

  void start() {
    unawaited(_recomputePartless());
    unawaited(_relabelSampleV2());
    unawaited(_recheckSampleSplits());
    _sub ??= _db.watchTripsAwaitingSplit().listen((_) => unawaited(_kick()));
    _liveTimer ??=
        Timer.periodic(liveInterval, (_) => unawaited(_liveTick()));
    unawaited(_liveTick());
  }

  void dispose() {
    _flushNoData();
    _sub?.cancel();
    _sub = null;
    _liveTimer?.cancel();
    _liveTimer = null;
    live.dispose();
  }

  Future<void> _liveTick() async {
    if (_liveBusy) return;
    _liveBusy = true;
    try {
      final open = await _db.getOpenTrips();
      // dispose() мог прийти, пока шёл запрос: ValueNotifier после
      // dispose писать нельзя.
      if (_liveTimer == null) return;
      if (open.isEmpty) {
        _liveReset();
        live.value = null;
        _liveState = null;
        return;
      }
      // getOpenTrips упорядочен по началу: последняя — текущая поездка.
      // Экран дополнительно сверяет id с поездкой, которую показывает.
      final t = open.last;
      if (t.id != _liveTripId) _liveReset(t.id);
      final now = DateTime.now();
      final upTo = await _db.maxHalSampleId();
      final rows = await _db.halSignalRowsInIdRange(
          _liveMaxId, upTo, t.startedAt, EnergySplitModel.signals);
      // Такты не пересекаются (_liveBusy), поездка за время запроса не
      // меняется; проверяется только dispose().
      if (_liveTimer == null) return;
      _liveMaxId = upTo;
      if (rows.isNotEmpty) {
        // Строки идут по id; по времени они почти всегда тоже по порядку.
        // Сортировка только если порядок нарушен (фоновый журнал пишет
        // пакетами задним числом). Равные времена — в любом порядке, как
        // у halSignalsBetween при расчёте после закрытия.
        final ordered = (_livePts.isEmpty ||
                !rows.first.ts.isBefore(_livePts.last.ts)) &&
            _sortedByTs(rows);
        _livePts.addAll(rows);
        if (!ordered) _livePts.sort((a, b) => a.ts.compareTo(b.ts));
      }
      // v0.2.42+241: суммы — из живого счёта HalTelemetryService
      // ([liveSums]), набранные к этому такту. Extra пишется раз в минуту
      // со своим сдвигом: по нему после третьей минуты строка пропадала бы
      // на такт-два, пока не придёт запись с 3 минутами покрытия. Extra —
      // запасной путь (сервис HAL ещё не создан, процесс перезапущен).
      final ev = liveSums?.call(t.id) ?? EventEnergySums.fromExtra(t.extra);
      if (_livePts.isEmpty && ev == null) {
        _setLive(t.id, null, 'hidden reason=no_data', null);
        return;
      }
      // v0.2.34+233: тот же выбор источника и те же проверки, что после
      // закрытия ([computeTripEnergySplit]).
      final r = computeTripEnergySplit(ev, _livePts, t.startedAt, now);
      final sh = energySplitShares(r.motionKwh, r.climateKwh, r.otherKwh);
      if (sh != null) {
        _setLive(t.id, LiveEnergySplit(t.id, sh, model: r.model), 'shown', r);
      } else if (now.difference(t.startedAt).inSeconds <
          EnergySplitModel.minTripSeconds) {
        _setLive(t.id, LiveEnergySplit(t.id, null, model: r.model),
            'calculating', r);
      } else {
        // Решение владельца 29.11: проверка не прошла или данных мало —
        // строки нет, без подписей о нехватке данных.
        _setLive(t.id, null, 'hidden reason=${_liveHideReason(r)}', r);
      }
    } catch (e) {
      debugPrint('EnergySplit: live pass failed: $e');
    } finally {
      _liveBusy = false;
    }
  }

  /// v0.2.42+241: значение живой строки и строка в app_log на каждую смену
  /// состояния (показана, считается, скрыта с причиной) — маркер для
  /// проверки по экспорту. Состояние помнится по поездке, повтор не пишется.
  void _setLive(
      int tripId, LiveEnergySplit? v, String state, EnergySplitResult? r) {
    live.value = v;
    final key = '$tripId $state';
    if (key == _liveState) return;
    _liveState = key;
    debugPrint('EnergySplit: live trip $tripId $state'
        '${r == null ? '' : ' coverage=${r.coverage.toStringAsFixed(2)} '
            'covered=${r.coveredSeconds}s model=${r.model}'}');
  }

  String? _liveState;

  /// Причина, по которой строки нет: отказ проверки, меньше 3 минут
  /// покрытия или частей нет (пак не положителен, нет данных модели).
  static String _liveHideReason(EnergySplitResult r) =>
      r.rejected ??
      (r.coveredSeconds < EnergySplitModel.minTripSeconds
          ? 'covered_below_${EnergySplitModel.minTripSeconds}s'
          : 'no_parts');

  /// v0.2.30+229 — РАЗОВЫЙ ПЕРЕСЧЁТ ПОД ПОРОГ 3 МИНУТЫ. Поездкам с
  /// моделью без частей разделение снимается, и наблюдение за таблицей
  /// посчитает их заново: от 3 минут они получат части, короче — снова
  /// модель без частей; все уйдут на сервер (правило [onTripsSplit]).
  /// Только поездки не старше первого сэмпла hal_samples: старшие
  /// пересчитать не по чему, а снятие отметки сделало бы их «без данных»
  /// и стёрло бы локально пак, который есть.
  Future<void> _recomputePartless() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(recomputeKey) ?? false) return;
      final since = await _db.earliestHalSampleAt();
      final n = since == null ? 0 : await _db.clearPartlessEnergySplitSince(since);
      await prefs.setBool(recomputeKey, true);
      debugPrint('EnergySplit: $n trip(s) without parts queued for '
          'recompute (threshold ${EnergySplitModel.minTripSeconds} s, +229)');
    } catch (e) {
      debugPrint('EnergySplit: recompute pass failed: $e');
    }
  }

  /// v0.2.34+233 — ПЕРЕСЧЁТ ПО ПРАВИЛУ, А НЕ ПО СПИСКУ. Каждая закрытая
  /// поездка с моделью `v2` без событийных сумм посчитана по hal_samples —
  /// это оценка. Если её hal_samples ещё здесь (начало не раньше первого
  /// сэмпла), разделение снимается, наблюдение посчитает её заново (`v2s`
  /// по нынешнему правилу, части в сумме = пак) и отправит: повтор с
  /// моделью заменяет на сервере все шесть полей (Друг 2). Если данных
  /// нет — меняется только локальная метка, без отправки: на сервере
  /// поездку поправит устройство, у которого данные есть, а телефон не
  /// шлёт чужие поездки.
  Future<void> _relabelSampleV2() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(relabelKey) ?? false) return;
      final since = await _db.earliestHalSampleAt();
      var recompute = 0;
      var relabel = 0;
      for (final t in await _db.closedTripsWithSplitModel(
          EnergySplitModel.versionV2)) {
        if (EventEnergySums.fromExtra(t.extra) != null) continue;
        if (since != null && !t.startedAt.isBefore(since)) {
          await _db.clearEnergySplit(t.id);
          recompute++;
        } else {
          await _db.setEnergySplitModel(t.id, EnergySplitModel.versionV2s);
          relabel++;
        }
      }
      await prefs.setBool(relabelKey, true);
      debugPrint('EnergySplit: v2 without event sums -> v2s: '
          '$recompute recomputed from hal_samples, $relabel relabelled '
          'locally (+233)');
    } catch (e) {
      debugPrint('EnergySplit: v2s relabel pass failed: $e');
    }
  }

  /// v0.2.35+234 — ПЕРЕПРОВЕРКА ОЦЕНОК ПО ПРАВИЛУ. Каждая закрытая поездка
  /// v2s с частями посчитана без проверок Друга 3. Если её hal_samples
  /// ещё здесь, разделение снимается; наблюдение посчитает её заново, уже
  /// с проверками ([checkSampleSplit]), и отправит — пустые части на
  /// сервере стирают старые (правило Друга 2). Без данных поездку проверить
  /// нечем, и она не трогается.
  Future<void> _recheckSampleSplits() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(recheckKey) ?? false) return;
      final since = await _db.earliestHalSampleAt();
      var n = 0;
      if (since != null) {
        for (final t in await _db.closedTripsWithSplitModel(
            EnergySplitModel.versionV2s)) {
          if (t.energyMotionKwh == null) continue;
          if (t.startedAt.isBefore(since)) continue;
          await _db.clearEnergySplit(t.id);
          n++;
        }
      }
      await prefs.setBool(recheckKey, true);
      debugPrint('EnergySplit: v2s with parts re-checked: $n cleared for '
          'recompute with the Friend 3 checks (+234)');
    } catch (e) {
      debugPrint('EnergySplit: v2s re-check pass failed: $e');
    }
  }

  static bool _sortedByTs(List<({DateTime ts, String name, double v})> xs) {
    for (var i = 1; i < xs.length; i++) {
      if (xs[i].ts.isBefore(xs[i - 1].ts)) return false;
    }
    return true;
  }

  Future<void> _kick() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _runPending();
      } while (_again);
    } catch (e) {
      debugPrint('EnergySplit: pass failed: $e');
    } finally {
      _busy = false;
    }
  }

  Future<void> _runPending() async {
    final pending = await _db.tripsAwaitingSplit();
    if (pending.isEmpty) return;
    final first = await _db.earliestHalSampleAt();
    final split = <int>[];
    var noData = 0;
    for (final t in pending) {
      final end = t.endedAt;
      if (end == null) continue;
      // v0.2.34+233: событийные суммы поездки. Если по ним считается
      // (computeTripEnergySplit возьмёт их), hal_samples не читаются.
      final ev = EventEnergySums.fromExtra(t.extra);
      // v0.2.42+241: суммы есть — считается только по ним.
      final byEvents = ev != null;
      final pts = (byEvents || first == null || end.isBefore(first))
          ? const <({DateTime ts, String name, double v})>[]
          : await _db.halSignalsBetween(
              t.startedAt, end, EnergySplitModel.signals);
      if (!byEvents && pts.isEmpty) {
        // Нет данных HAL — поездка с телефона, чужая из облака или старше
        // хранения. Отметка только локальная (покрытие 0, модель пуста):
        // такая поездка НЕ шлёт полей разделения и не может стереть
        // разделение, посчитанное на другом устройстве.
        await _db.writeEnergySplit(t.id, coverage: 0);
        noData++;
        continue;
      }
      final r = computeTripEnergySplit(ev, pts, t.startedAt, end);
      final used = t.energyUsedKwh;
      // Решение владельца 05.11: части в кВт·ч = доля по батарее ×
      // energy_used_kwh, чтобы их сумма совпадала со строкой «Энергия».
      // v0.2.32+231: только для v1. У v2 масштаба нет: energy_used_kwh
      // считается по SOC, и масштаб перенёс бы погрешность SOC на части
      // (Друг 3); части v2 в сумме дают energy_pack_kwh (Друг 2 принял).
      final k = (r.model == EnergySplitModel.version &&
              r.hasSplit &&
              used != null &&
              r.packKwh > 0)
          ? used / r.packKwh
          : 1.0;
      await _db.writeEnergySplit(
        t.id,
        coverage: r.coverage,
        packKwh: r.packKwh,
        motionKwh: r.motionKwh == null ? null : r.motionKwh! * k,
        climateKwh: r.climateKwh == null ? null : r.climateKwh! * k,
        otherKwh: r.otherKwh == null ? null : r.otherKwh! * k,
        model: r.model,
      );
      debugPrint('EnergySplit: trip ${t.id} '
          '${r.hasSplit ? 'move=${(r.motionKwh! * k).toStringAsFixed(3)} '
              'climate=${(r.climateKwh! * k).toStringAsFixed(3)} '
              'other=${(r.otherKwh! * k).toStringAsFixed(3)}' : 'no split'} '
          'windows=${r.coveredSeconds ~/ 60} '
          'coverage=${r.coverage.toStringAsFixed(2)} '
          'pack=${r.packKwh.toStringAsFixed(3)} used=$used '
          '${r.tractionKwh == null ? '' : 'traction=${r.tractionKwh!.toStringAsFixed(3)} '
              'regen=${r.regenKwh!.toStringAsFixed(3)} '}'
          '${_eventsLog(r)}'
          '${r.rejected == null ? '' : 'rejected=${r.rejected} '}'
          'model=${r.model}');
      // v0.2.30+229: любая записанная модель — на отправку (см. onTripsSplit).
      split.add(t.id);
    }
    if (noData > 0) _noteNoData(noData);
    if (split.isNotEmpty) onTripsSplit?.call(split);
  }

  /// v0.2.34+233: подробности событийной v2 для строки EnergySplit —
  /// маркер для проверки по экспорту (покрытие, разрывы, отрицательные
  /// интервалы, рекуперация инвертор/вал, минуты бортовой сети, число
  /// событий по сигналам и причина отказа, если проверка не прошла).
  static String _eventsLog(EnergySplitResult r) {
    final e = r.events;
    if (e == null) return '';
    final ratio = e.regenRatio;
    final counts = [
      for (var i = 0; i < EventEnergySums.signals.length; i++)
        '${EventEnergySums.signals[i]}:${e.counts[i]}'
    ].join(',');
    return 'events cov=${e.coveredSeconds.toStringAsFixed(0)}s '
        'gaps=${e.gaps} neg=${e.negativeIntervals} '
        'shaft=${e.shaftTractionKwh.toStringAsFixed(3)}/'
        '${e.shaftRegenKwh.toStringAsFixed(3)} '
        'regen_ratio=${ratio == null ? '-' : ratio.toStringAsFixed(3)} '
        'minutes=${e.minutes} low=${e.minutesLow} below_neg=${e.minutesNegative} '
        'below_run=${e.minutesBelowRun} run=${e.negRunMax ?? '-'} '
        'min_kw=${e.minuteMinKw == null ? '-' : e.minuteMinKw!.toStringAsFixed(2)} '
        // +238: окна ниже −0.3 кВт, самое низкое окно, шумовые минуты.
        'w2=${e.windowsBelowRun ?? '-'} '
        'w2_min=${e.windowMinKw == null ? '-' : e.windowMinKw!.toStringAsFixed(2)} '
        'noise=${e.noiseMinutes.isEmpty ? '-' : e.noiseMinutes.join('/')} '
        'n=$counts '
        '${e.batteryRegenKwh == null ? '' : 'regen_bat=${e.batteryRegenKwh!.toStringAsFixed(3)} '}'
        '${_firehoseLog(e)}';
  }

  /// v0.2.35+234: сверка итога со счётчиками firehose (Друг 3): разряд и
  /// заряд за цикл включения (0x2D0, шаг 0.1 кВт·ч, сброс при выключении —
  /// сравнивать только по концу поездки) и остаток пака (0x2EE). Значение
  /// меньше начального у счётчика — сброс внутри поездки, разность не
  /// пишется. `fh_st` — сверка контрольных полей с HAL; при `mismatch`
  /// числа firehose недостоверны.
  static String _firehoseLog(EventEnergySums e) {
    if (e.firehose.isEmpty && e.firehoseStatus == null) return '';
    String delta(String k, {bool down = false}) {
      final v = e.firehose[k];
      if (v == null) return '-';
      final d = down ? v.$1 - v.$2 : v.$2 - v.$1;
      if (!down && d < 0) return 'reset';
      return d.toStringAsFixed(1);
    }
    return 'fh_st=${e.firehoseStatus ?? '-'} '
        'fh_dis=${delta('gb_cycle_discharge_kwh')} '
        'fh_reg=${delta('gb_cycle_regen_kwh')} '
        'fh_rem_drop=${delta('gb_remaining_energy_kwh', down: true)} ';
  }

  /// v0.2.31+230 — ОДНА СТРОКА НА ПРОХОД. Восстановление из облака вносит
  /// поездки пачками, и каждая пачка запускала [_runPending] со своей
  /// строкой «N trip(s) without HAL data — skipped»: в экспорте 09.11 11:20
  /// это около 150 строк из 250 в app_log. Теперь счёт копится и пишется
  /// одной строкой, когда пачки перестали приходить на [noDataQuiet].
  /// Отметки в базе пишутся как прежде, сразу; откладывается только строка.
  static const Duration noDataQuiet = Duration(seconds: 10);
  int _noDataPending = 0;
  Timer? _noDataTimer;

  void _noteNoData(int n) {
    _noDataPending += n;
    _noDataTimer?.cancel();
    _noDataTimer = Timer(noDataQuiet, _flushNoData);
  }

  void _flushNoData() {
    _noDataTimer?.cancel();
    _noDataTimer = null;
    if (_noDataPending == 0) return;
    debugPrint('EnergySplit: $_noDataPending trip(s) without HAL data — '
        'skipped (local mark only)');
    _noDataPending = 0;
  }
}
