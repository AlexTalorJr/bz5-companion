/// v0.2.54+253 — ПАСПОРТ БАТАРЕИ: ЧИСЛА.
///
/// Чистый расчёт из того, что лежит в базе; рисование — отдельно
/// (battery_passport_pdf.dart). Читать его будет покупатель машины,
/// поэтому:
/// * раздел без достаточных данных отдаёт null, а не ноль;
/// * вывод словами делается только по правилу с порогом;
/// * снимки (под нагрузкой и без) и дневные итоги (только без нагрузки) не
///   соединяются в один ряд: разница между ними — способ замера;
/// * что владелец скрыл или исправил в журнале зарядок, указано числом.
library;

import '../data/battery_day_codec.dart';
import '../data/database.dart';
import '../data/dilink_vehicles.dart';
import '../data/passport_rows.dart';
import 'battery_alerts.dart' show batteryTempGroup, medianOf;
import 'battery_day_calc.dart' show ValueCounts, batteryDayKey;
import 'charge_journal.dart' show ChargeView;

/// Точка графика SOH машины: с этого пробега и дня — это значение.
typedef SohStep = ({DateTime ts, double km, double soh});

/// Замеры SOH по ампер-часам.
typedef SohMeasured = ({
  double median,
  double min,
  double max,
  int count,
  DateTime lastAt,
  double lastCoveredPct,
});

/// Из дневных итогов: разброс и крайние ячейки — без нагрузки, крайние
/// напряжения — за весь день, с разгоном и зарядкой.
typedef RestCells = ({
  int days,
  DateTime from,
  DateTime to,
  double spreadMv,
  List<double?> bySoc,
  List<(int, double)> lowest,
  List<(int, double)> highest,
  int lowestCount,
  double minV,
  DateTime minAt,
  double maxV,
  DateTime maxAt,
});

typedef PassportMonth = ({int year, int month});

/// Разброс по месяцам при одной температуре, только в поездках: на
/// стоянке и на зарядке он другой, и месяцы сравнивались бы разные.
/// null — мало показаний.
typedef SpreadRow = ({int group, List<double?> byMonth});

typedef ChargeKindSum = ({int count, double kwh});

typedef PassportCharges = ({
  int count,
  double kwh,
  int exact,
  ChargeKindSum ac,
  ChargeKindSum dc,
  ChargeKindSum unknown,
  double startMedianPct,
  int to95,
  int below20,
  int below10,
  int hidden,
  int kindByOwner,
  Map<PassportMonth, double> byMonth,
});

class BatteryPassport {
  const BatteryPassport({
    required this.createdAt,
    required this.model,
    required this.vin,
    required this.spec,
    required this.fromAt,
    required this.fromKm,
    required this.odometerKm,
    required this.sohSteps,
    required this.sohMeasured,
    required this.rest,
    required this.insulationMohm,
    required this.insulationMinMohm,
    required this.insulationDays,
    required this.tempMinC,
    required this.tempMaxC,
    required this.dcPeakKw,
    required this.dcPeakAt,
    required this.dcPeakSoc,
    required this.months,
    required this.spreadByMonth,
    required this.charges,
    required this.useByMonth,
    required this.kmByMonth,
  });

  final DateTime createdAt;

  /// «bZ5», «bZ3»; null — модель неизвестна.
  final String? model;

  /// Только если владелец включил показ.
  final String? vin;

  /// null — о батарее этой модели данных нет.
  final BatterySpec? spec;

  /// Начало учёта. null — ни одного показания пробега.
  final DateTime? fromAt;
  final double? fromKm;
  final double? odometerKm;

  final List<SohStep> sohSteps;
  final SohMeasured? sohMeasured;
  final RestCells? rest;
  final double? insulationMohm;
  final double? insulationMinMohm;
  final int insulationDays;
  final double? tempMinC;
  final double? tempMaxC;
  final double? dcPeakKw;
  final DateTime? dcPeakAt;
  final double? dcPeakSoc;

  /// Последние месяцы с данными, старые первыми, не больше двенадцати.
  final List<PassportMonth> months;
  final List<SpreadRow> spreadByMonth;
  final PassportCharges? charges;

  /// Расход, кВт·ч/100 км.
  final Map<PassportMonth, double> useByMonth;

  /// Пробег по одометру: в поездки попадает не весь путь.
  final Map<PassportMonth, double> kmByMonth;

  double? get sohPct => sohSteps.isEmpty ? null : sohSteps.last.soh;

  /// Полных батарей заряжено за период учёта.
  double? get cycles {
    final s = spec, c = charges;
    return s == null || c == null ? null : c.kwh / s.kwh;
  }

  /// Одна и та же ячейка самая низкая больше половины времени.
  int? get weakCell {
    final r = rest;
    if (r == null || r.lowest.isEmpty) return null;
    final (cell, share) = r.lowest.first;
    return share > 0.5 ? cell : null;
  }

  /// Как изменился разброс при одинаковой температуре: самый длинный ряд.
  /// [grew] — в полтора раза и не меньше чем на 3 мВ. null — сравнить
  /// нечего: одна температура попалась меньше чем в трёх месяцах.
  ({
    int group,
    PassportMonth from,
    double before,
    PassportMonth to,
    double after,
    bool grew
  })? get spreadTrend {
    ({int first, int last, SpreadRow row})? best;
    for (final r in spreadByMonth) {
      final at = [
        for (var i = 0; i < r.byMonth.length; i++)
          if (r.byMonth[i] != null) i
      ];
      if (at.length < 3) continue;
      if (best == null || at.last - at.first > best.last - best.first) {
        best = (first: at.first, last: at.last, row: r);
      }
    }
    if (best == null) return null;
    final a = best.row.byMonth[best.first]!, b = best.row.byMonth[best.last]!;
    return (
      group: best.row.group,
      from: months[best.first],
      before: a,
      to: months[best.last],
      after: b,
      grew: b >= a * 1.5 && b >= a + 3,
    );
  }

  /// Итоги старше стольких дней в «без нагрузки» не входят: паспорт — о
  /// нынешнем состоянии.
  static const int restWindowDays = 30;
  static const int _minRestSamples = 100;
  static const int _minReadings = 30;
  static const int _minInsulation = 20;

  factory BatteryPassport.build({
    required DateTime now,
    required String? model,
    required String? vin,
    required List<PassportSnapshot> snapshots,
    required List<PassportTrip> trips,
    required List<Charge> charges,
    required List<BatteryDay> days,
    required List<({DateTime at, double pct, double coveredPct})> measured,
  }) {
    final odo = [
      for (final s in snapshots)
        if ((s.odometerKm ?? 0) > 0) s
    ];
    final ch = _charges(charges);
    final peak = _dcPeak(snapshots, charges);
    final kmByMonth = _kmByMonth(odo);
    final use = _useByMonth(trips);
    final spread = <(PassportMonth, int), ValueCounts>{};
    for (final s in snapshots) {
      final soc = s.soc, mv = s.spreadMv, t = s.tempC;
      if (soc == null || mv == null || t == null) continue;
      if (!s.inTrip || (s.chargeKw ?? 0) > 0) continue;
      if (soc < 40 || soc > 80 || mv < 0) continue;
      spread
          .putIfAbsent((_monthOf(s.ts), batteryTempGroup(t)),
              () => ValueCounts(10))
          .add(mv);
    }
    final all = <PassportMonth>{
      ...kmByMonth.keys,
      ...use.keys,
      ...?ch?.byMonth.keys,
    }.toList()
      ..sort((a, b) => a.year != b.year ? a.year - b.year : a.month - b.month);
    final months = all.length > 12 ? all.sublist(all.length - 12) : all;
    final temps = [
      for (final t in trips) ...[
        if (t.minTempC != null) t.minTempC!,
        if (t.maxTempC != null) t.maxTempC!,
      ]
    ];
    final recent = _recentDays(days);
    final ins = [
      for (final d in recent)
        if (d.insulationMohm != null && d.insulationSamples >= _minInsulation)
          d
    ];
    double? low;
    for (final d in ins) {
      final m = d.insulationMinMohm;
      if (m != null && (low == null || m < low)) low = m;
    }
    return BatteryPassport(
      createdAt: now,
      model: model,
      vin: vin,
      spec: kBatterySpecs[model],
      fromAt: odo.isEmpty ? null : odo.first.ts,
      fromKm: odo.isEmpty ? null : odo.first.odometerKm,
      odometerKm: odo.isEmpty ? null : odo.last.odometerKm,
      sohSteps: _sohSteps(odo),
      sohMeasured: _measured(measured),
      rest: _rest(recent),
      insulationMohm: medianOf(ins.map((d) => d.insulationMohm!)),
      insulationMinMohm: low,
      insulationDays: ins.length,
      tempMinC: temps.isEmpty ? null : temps.reduce((a, b) => a < b ? a : b),
      tempMaxC: temps.isEmpty ? null : temps.reduce((a, b) => a > b ? a : b),
      dcPeakKw: peak?.kw,
      dcPeakAt: peak?.at,
      dcPeakSoc: peak?.soc,
      months: months,
      spreadByMonth: [
        for (final g in const [3, 2, 1, 0])
          if (months.any(
              (m) => (spread[(m, g)]?.count ?? 0) >= _minReadings))
            (
              group: g,
              byMonth: [
                for (final m in months)
                  (spread[(m, g)]?.count ?? 0) >= _minReadings
                      ? spread[(m, g)]!.median
                      : null
              ]
            )
      ],
      charges: ch,
      useByMonth: use,
      kmByMonth: kmByMonth,
    );
  }

  static PassportMonth _monthOf(DateTime t) => (year: t.year, month: t.month);

  /// Медиана дня, иначе значение на границе (91↔92) чертило бы забор; шаг
  /// записывается, когда новое значение держится два дня подряд.
  static List<SohStep> _sohSteps(List<PassportSnapshot> odo) {
    final byDay = <String, List<PassportSnapshot>>{};
    for (final s in odo) {
      final v = s.soh;
      if (v == null || v < 40 || v > 100) continue;
      byDay
          .putIfAbsent('${s.ts.year}-${s.ts.month}-${s.ts.day}', () => [])
          .add(s);
    }
    final points = <SohStep>[
      for (final l in byDay.values)
        (
          ts: l.first.ts,
          km: l.first.odometerKm!,
          soh: medianOf(l.map((s) => s.soh!))!.roundToDouble()
        )
    ];
    final out = <SohStep>[];
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      if (out.isEmpty) {
        out.add(p);
        continue;
      }
      if (p.soh == out.last.soh) continue;
      if (i + 1 == points.length || points[i + 1].soh == p.soh) out.add(p);
    }
    return out;
  }

  static SohMeasured? _measured(
      List<({DateTime at, double pct, double coveredPct})> m) {
    if (m.isEmpty) return null;
    final s = [...m]..sort((a, b) => a.at.compareTo(b.at));
    final v = [for (final x in s) x.pct]..sort();
    return (
      median: medianOf(v)!,
      min: v.first,
      max: v.last,
      count: s.length,
      lastAt: s.last.at,
      lastCoveredPct: s.last.coveredPct,
    );
  }

  /// Последние [restWindowDays] суток одного способа расчёта.
  static List<BatteryDay> _recentDays(List<BatteryDay> days) {
    if (days.isEmpty) return const [];
    final edge = batteryDayKey(DateTime.parse(days.last.day)
        .subtract(const Duration(days: restWindowDays - 1)));
    return [
      for (final d in days)
        if (d.calcVersion == days.last.calcVersion &&
            d.day.compareTo(edge) >= 0)
          d
    ];
  }

  static RestCells? _rest(List<BatteryDay> days) {
    final spread = ValueCounts(10);
    final bySoc = [for (var i = 0; i < 10; i++) ValueCounts(10)];
    final low = <int, int>{}, high = <int, int>{};
    double? minV, maxV;
    String? minDay, maxDay;
    for (final d in days) {
      final m = d.restSpreadMv;
      if (m != null) spread.add(m, d.restSamples);
      final b = d.bySoc;
      for (var i = 0; i < 10; i++) {
        final (n, v) = b[i];
        if (v != null) bySoc[i].add(v, n);
      }
      d.lowest.forEach((k, n) => low[k] = (low[k] ?? 0) + n);
      d.highest.forEach((k, n) => high[k] = (high[k] ?? 0) + n);
      final lo = d.cellMinV, hi = d.cellMaxV;
      if (lo != null && (minV == null || lo < minV)) {
        minV = lo;
        minDay = d.day;
      }
      if (hi != null && (maxV == null || hi > maxV)) {
        maxV = hi;
        maxDay = d.day;
      }
    }
    if (spread.count < _minRestSamples || minV == null || maxV == null) {
      return null;
    }
    List<(int, double)> top(Map<int, int> m) {
      final sum = m.values.fold(0, (a, b) => a + b);
      final l = m.entries.toList()
        ..sort((a, b) => a.value != b.value
            ? b.value.compareTo(a.value)
            : a.key.compareTo(b.key));
      return [for (final e in l.take(4)) (e.key, e.value / sum)];
    }

    return (
      days: days.length,
      from: DateTime.parse(days.first.day),
      to: DateTime.parse(days.last.day),
      spreadMv: spread.median!,
      bySoc: [for (final b in bySoc) b.count >= _minReadings ? b.median : null],
      lowest: top(low),
      highest: top(high),
      lowestCount: low.length,
      minV: minV,
      minAt: DateTime.parse(minDay!),
      maxV: maxV,
      maxAt: DateTime.parse(maxDay!),
    );
  }

  static PassportCharges? _charges(List<Charge> all) {
    final shown = [
      for (final c in all)
        if (!c.dismissed) c
    ];
    if (shown.isEmpty) return null;
    ChargeKindSum of(String kind) {
      final l = shown.where((c) => c.shownKind == kind);
      return (
        count: l.length,
        kwh: l.fold(0.0, (a, c) => a + c.energyKwh)
      );
    }

    final byMonth = <PassportMonth, double>{};
    for (final c in shown) {
      final m = _monthOf(c.startedAt);
      byMonth[m] = (byMonth[m] ?? 0) + c.energyKwh;
    }
    int count(bool Function(Charge) f) => shown.where(f).length;
    return (
      count: shown.length,
      kwh: shown.fold(0.0, (a, c) => a + c.energyKwh),
      exact: count((c) => c.energySource == 'bms'),
      ac: of('ac'),
      dc: of('dc'),
      unknown: of('unknown'),
      startMedianPct: medianOf(shown.map((c) => c.socStart))!,
      to95: count((c) => c.socEnd >= 95),
      below20: count((c) => c.socStart < 20),
      below10: count((c) => c.socStart < 10),
      hidden: all.length - shown.length,
      kindByOwner:
          count((c) => c.kindOwner != null && c.kindOwner != c.kind),
      byMonth: byMonth,
    );
  }

  /// Наибольшее из снимков и журнала.
  static ({double kw, DateTime at, double? soc})? _dcPeak(
      List<PassportSnapshot> snapshots, List<Charge> charges) {
    ({double kw, DateTime at, double? soc})? best;
    void take(double? kw, DateTime at, double? soc) {
      if (kw != null && kw > 11 && (best == null || kw > best!.kw)) {
        best = (kw: kw, at: at, soc: soc);
      }
    }

    for (final s in snapshots) {
      take(s.chargeKw, s.ts, s.soc);
    }
    for (final c in charges) {
      if (!c.dismissed) take(c.peakKw, c.startedAt, null);
    }
    return best;
  }

  static Map<PassportMonth, double> _useByMonth(List<PassportTrip> trips) {
    final sum = <PassportMonth, (double, double)>{};
    for (final t in trips) {
      final km = t.km, kwh = t.kwh;
      if (km == null || kwh == null || km <= 0 || kwh <= 0) continue;
      final m = _monthOf(t.ts);
      final o = sum[m] ?? (0.0, 0.0);
      sum[m] = (o.$1 + km, o.$2 + kwh);
    }
    return {
      for (final e in sum.entries)
        if (e.value.$1 >= 20) e.key: e.value.$2 / e.value.$1 * 100
    };
  }

  static Map<PassportMonth, double> _kmByMonth(List<PassportSnapshot> odo) {
    final out = <PassportMonth, double>{};
    double? last;
    for (final s in odo) {
      final km = s.odometerKm!;
      // Одометр назад не идёт: одиночное меньшее число — сбой чтения.
      if (last != null && km > last) {
        final m = _monthOf(s.ts);
        out[m] = (out[m] ?? 0) + km - last;
      }
      if (last == null || km > last) last = km;
    }
    return out;
  }
}
