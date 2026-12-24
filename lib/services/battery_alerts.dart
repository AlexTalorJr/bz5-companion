/// v0.2.54+253 — ПРЕДУПРЕЖДЕНИЯ О БАТАРЕЕ ПО ДНЕВНЫМ ИТОГАМ.
///
/// Чистый расчёт: сравнение машины с ней самой. Один плохой день — не
/// предупреждение: 28.11 изоляция 12,5 МОм получилась из двух замеров.
/// Поэтому день обязан набрать минимум замеров, а отклонение —
/// продержаться несколько дней подряд. На экспортах BZ5 (26 дней) и BZ3
/// (9 дней) предупреждений нет: изоляция не ниже 17 МОм, разброс не больше
/// 12 мВ.
library;

import '../data/battery_day_codec.dart';
import '../data/cell_spread_norm.dart';
import '../data/database.dart';

enum BatteryAlertKind { insulation, spread }

/// [value] — последний день, [usual] — обычное для этой машины (null —
/// сравнить ещё не с чем).
typedef BatteryAlert = ({
  BatteryAlertKind kind,
  String day,
  double value,
  double? usual,
});

/// Изоляция: медиана дня ниже этого, МОм, столько дней подряд.
const double kInsulationLowMohm = 10;
const int kInsulationDays = 2;
const int kInsulationMinSamples = 20;

/// Разброс при заряде 40–80 %: больше обычного для LFP
/// ([kRestSpreadUsualMv]), вдвое выше обычного для этой машины и не меньше
/// чем на 10 мВ, столько дней подряд.
const double kSpreadTimes = 2;
const double kSpreadOverMv = 10;
const int kSpreadDays = 3;
const int kSpreadMinSamples = 30;

/// Сколько прошлых дней нужно, чтобы знать «обычно».
const int kSpreadUsualDays = 5;

/// Разброс сравнивается только при близкой температуре: на холоде он
/// больше и у исправной батареи.
int batteryTempGroup(double c) => c < 5
    ? 0
    : c < 15
        ? 1
        : c < 25
            ? 2
            : 3;

/// Для предупреждений холод делится ещё раз: между −20 и +4 °C разброс
/// меняется сильнее, чем между остальными группами. В паспорте групп
/// четыре, их же считает сервер.
int _alertTempGroup(double c) => c < -5 ? -1 : batteryTempGroup(c);

double? medianOf(Iterable<double> v) {
  final s = v.toList()..sort();
  if (s.isEmpty) return null;
  final n = s.length;
  return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// Действующие предупреждения. [all] — старые дни первыми.
List<BatteryAlert> batteryAlerts(List<BatteryDay> all) {
  if (all.isEmpty) return const [];
  // Дни, посчитанные иначе, с сегодняшними не сравниваются.
  final days = [
    for (final d in all)
      if (d.calcVersion == all.last.calcVersion) d
  ];
  final out = <BatteryAlert>[];

  final ins = [
    for (final d in days)
      if (d.insulationMohm != null &&
          d.insulationSamples >= kInsulationMinSamples)
        (day: d.day, v: d.insulationMohm!)
  ];
  if (ins.length >= kInsulationDays) {
    final cut = ins.length - kInsulationDays;
    if (ins.skip(cut).every((x) => x.v < kInsulationLowMohm)) {
      out.add((
        kind: BatteryAlertKind.insulation,
        day: ins.last.day,
        value: ins.last.v,
        usual: medianOf(ins.take(cut).map((x) => x.v)),
      ));
    }
  }

  final spread = [
    for (final d in days)
      if (d.restSpreadMidMv != null &&
          d.batteryTempC != null &&
          d.midSamples >= kSpreadMinSamples)
        (
          day: d.day,
          v: d.restSpreadMidMv!,
          group: _alertTempGroup(d.batteryTempC!)
        )
  ];
  if (spread.isNotEmpty) {
    final same =
        spread.where((x) => x.group == spread.last.group).toList();
    final cut = same.length - kSpreadDays;
    if (cut >= kSpreadUsualDays) {
      final usual = medianOf(same.take(cut).map((x) => x.v))!;
      if (same.skip(cut).every((x) =>
          x.v > kRestSpreadUsualMv &&
          x.v >= usual * kSpreadTimes &&
          x.v >= usual + kSpreadOverMv)) {
        out.add((
          kind: BatteryAlertKind.spread,
          day: same.last.day,
          value: same.last.v,
          usual: usual,
        ));
      }
    }
  }
  return out;
}
