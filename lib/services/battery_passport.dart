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
///
/// v0.2.55+254 — ОДИН НАБОР ЧИСЕЛ НА ДВА ИСТОЧНИКА. Паспорт по ссылке
/// считает сервер (§4.5) по тем же формулам и отдаёт готовые числа.
/// [BatteryPassport.toJson] даёт такой же набор из своего расчёта, с тем же
/// округлением, а рисуется всегда [BatteryPassport.fromJson]: PDF со
/// ссылкой, PDF без неё и страница показывают одинаковые знаки. Формулы
/// сверяются с сервером общими наборами test/data/passport_check*.json.
library;

import '../data/battery_code.dart';
import '../data/battery_day_codec.dart';
import '../data/cell_spread_norm.dart';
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
  double? startMedianPct,
  int to95,
  int below20,
  int below10,
  int hidden,
  int kindByOwner,
  Map<PassportMonth, double> byMonth,
});

/// Как изменился разброс при одинаковой температуре.
typedef SpreadTrend = ({
  int group,
  PassportMonth from,
  double before,
  PassportMonth to,
  double after,
  bool grew
});

/// Ссылка, для которой составлен паспорт.
typedef PassportLinkRef = ({String url, DateTime expiresAt});

class BatteryPassport {
  const BatteryPassport({
    required this.createdAt,
    required this.make,
    required this.model,
    required this.vin,
    required this.batteryCode,
    required this.battery,
    required this.spec,
    required this.dataUntil,
    required this.link,
    required this.fromAt,
    required this.fromKm,
    required this.odometerKm,
    required this.sohSteps,
    required this.sohMeasured,
    required this.rest,
    required this.weakCell,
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
    required this.spreadTrend,
    required this.cycles,
    required this.charges,
    required this.useByMonth,
    required this.kmByMonth,
  });

  final DateTime createdAt;

  /// «Toyota»; null — марка неизвестна.
  final String? make;

  /// «bZ5», «bZ3»; null — модель неизвестна.
  final String? model;

  /// Только если владелец включил показ. Код батареи опознаёт машину так
  /// же, поэтому выключатель у них один.
  final String? vin;
  final String? batteryCode;

  /// Дата выпуска и тип батареи.
  final BatteryInfo? battery;

  /// null — о батарее этой модели данных нет.
  final BatterySpec? spec;

  /// Последнее показание, по которому считалось.
  final DateTime? dataUntil;

  /// null — паспорт составлен на устройстве, без ссылки.
  final PassportLinkRef? link;

  /// Начало учёта. null — ни одного показания пробега.
  final DateTime? fromAt;
  final double? fromKm;
  final double? odometerKm;

  final List<SohStep> sohSteps;
  final SohMeasured? sohMeasured;
  final RestCells? rest;

  /// Одна и та же ячейка самая низкая больше половины времени.
  final int? weakCell;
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

  /// null — сравнить нечего: одна температура попалась меньше чем в трёх
  /// месяцах.
  final SpreadTrend? spreadTrend;

  /// Полных батарей заряжено за период учёта.
  final double? cycles;
  final PassportCharges? charges;

  /// Расход, кВт·ч/100 км.
  final Map<PassportMonth, double> useByMonth;

  /// Пробег по одометру: в поездки попадает не весь путь.
  final Map<PassportMonth, double> kmByMonth;

  double? get sohPct => sohSteps.isEmpty ? null : sohSteps.last.soh;

  static int? _weakCell(RestCells? r) {
    if (r == null || r.lowest.isEmpty) return null;
    final (cell, share) = r.lowest.first;
    return share > 0.5 ? cell : null;
  }

  /// Самый длинный ряд; при равенстве — более тёплый. [SpreadTrend.grew] —
  /// в полтора раза, не меньше чем на 3 мВ и больше обычного для LFP.
  /// Медианы лежат на сетке в 0,05 мВ и сравниваются в её шагах: в дробях
  /// 6,4 → 9,6 не дотягивало до полутора раз.
  static SpreadTrend? _trend(
      List<SpreadRow> rows, List<PassportMonth> months) {
    ({int first, int last, SpreadRow row})? best;
    for (final r in rows) {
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
    final before = best.row.byMonth[best.first]!;
    final after = best.row.byMonth[best.last]!;
    final a = (before * 20).round(), b = (after * 20).round();
    return (
      group: best.row.group,
      from: months[best.first],
      before: before,
      to: months[best.last],
      after: after,
      grew: 2 * b >= 3 * a &&
          b >= a + 60 &&
          b > (kRestSpreadUsualMv * 20).round(),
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
    required List<PassportSnapshot> snapshots,
    required List<PassportTrip> trips,
    required List<Charge> charges,
    required List<BatteryDay> days,
    required List<({DateTime at, double pct, double coveredPct})> measured,
    BatteryInfo? battery,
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
    final spec = kBatterySpecs[model];
    final rest = _rest(recent);
    final rows = <SpreadRow>[
      for (final g in const [3, 2, 1, 0])
        if (months.any((m) => (spread[(m, g)]?.count ?? 0) >= _minReadings))
          (
            group: g,
            byMonth: [
              for (final m in months)
                (spread[(m, g)]?.count ?? 0) >= _minReadings
                    ? spread[(m, g)]!.median
                    : null
            ]
          )
    ];
    return BatteryPassport(
      createdAt: now,
      make: model == null ? null : kSupportedMake,
      model: model,
      vin: null,
      batteryCode: null,
      battery: battery,
      spec: spec,
      dataUntil: snapshots.isEmpty ? null : snapshots.last.ts,
      link: null,
      fromAt: odo.isEmpty ? null : odo.first.ts,
      fromKm: odo.isEmpty ? null : odo.first.odometerKm,
      odometerKm: odo.isEmpty ? null : odo.last.odometerKm,
      sohSteps: _sohSteps(odo),
      sohMeasured: _measured(measured),
      rest: rest,
      weakCell: _weakCell(rest),
      insulationMohm: medianOf(ins.map((d) => d.insulationMohm!)),
      insulationMinMohm: low,
      insulationDays: ins.length,
      tempMinC: temps.isEmpty ? null : temps.reduce((a, b) => a < b ? a : b),
      tempMaxC: temps.isEmpty ? null : temps.reduce((a, b) => a > b ? a : b),
      dcPeakKw: peak?.kw,
      dcPeakAt: peak?.at,
      dcPeakSoc: peak?.soc,
      months: months,
      spreadByMonth: rows,
      spreadTrend: _trend(rows, months),
      cycles: spec == null || ch == null || ch.count == 0
          ? null
          : ch.kwh / spec.kwh,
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
    // Датой, а не часами: в странах с переводом часов весной «29 раз по 24
    // часа» назад попадает на день раньше.
    final last = DateTime.parse(days.last.day);
    final edge = batteryDayKey(
        DateTime(last.year, last.month, last.day - restWindowDays + 1));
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
    if (all.isEmpty) return null;
    final shown = [
      for (final c in all)
        if (!c.dismissed) c
    ];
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
      startMedianPct: medianOf(shown.map((c) => c.socStart)),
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

  // ── набор чисел §4.5 ──

  static const List<String> _groups = ['below_5', '5_15', '15_25', 'above_25'];

  /// Половина — от нуля, как на сервере: 5,05 → 5,1. toStringAsFixed видит
  /// 5,0499… и даёт 5,0.
  static double? _r(double? v, int digits) {
    if (v == null) return null;
    var p = 1;
    for (var i = 0; i < digits; i++) {
      p *= 10;
    }
    final n = (v.abs() * p + 1e-9).round() / p;
    return v < 0 && n != 0 ? -n : n;
  }

  static String _dayOf(DateTime t) => batteryDayKey(t);
  static String _monthKey(PassportMonth m) =>
      '${m.year}-${'${m.month}'.padLeft(2, '0')}';

  /// Все ключи всегда на месте; нет данных — null.
  Map<String, dynamic> toJson() {
    final m = sohMeasured, q = rest, c = charges, t = spreadTrend, s = spec;
    Map<String, dynamic> kind(ChargeKindSum k) =>
        {'count': k.count, 'kwh': _r(k.kwh, 2)};
    List<Map<String, dynamic>> cells(List<(int, double)> l) => [
          for (final (n, share) in l)
            {'cell': n, 'share_pct': _r(share * 100, 1)}
        ];
    Map<String, dynamic>? byMonth(Map<PassportMonth, double> v, int digits) {
      final out = {
        for (final x in months)
          if (v[x] != null) _monthKey(x): _r(v[x], digits)
      };
      return out.isEmpty ? null : out;
    }

    return {
      'make': make,
      'model': model,
      'battery': batteryInfoJson(battery),
      'spec': s == null ? null : {'kwh': s.kwh, 'ah': s.ah, 'cells': s.cells},
      'data_until': dataUntil?.toUtc().toIso8601String(),
      'period_from': fromAt == null ? null : _dayOf(fromAt!),
      'period_from_km': _r(fromKm, 1),
      'odometer_km': _r(odometerKm, 1),
      'soh_steps': sohSteps.isEmpty
          ? null
          : [
              for (final x in sohSteps)
                {'day': _dayOf(x.ts), 'km': _r(x.km, 1), 'soh': x.soh}
            ],
      'soh_measured': m == null
          ? null
          : {
              'median': _r(m.median, 1),
              'min': _r(m.min, 1),
              'max': _r(m.max, 1),
              'count': m.count,
              'last_day': _dayOf(m.lastAt),
              'last_covered_pct': _r(m.lastCoveredPct, 1),
            },
      'rest': q == null
          ? null
          : {
              'days': q.days,
              'from': _dayOf(q.from),
              'to': _dayOf(q.to),
              'spread_mv': _r(q.spreadMv, 1),
              'spread_by_soc': [for (final v in q.bySoc) _r(v, 1)],
              'lowest': cells(q.lowest),
              'highest': cells(q.highest),
              'lowest_different': q.lowestCount,
              'min_v': _r(q.minV, 3),
              'min_v_day': _dayOf(q.minAt),
              'max_v': _r(q.maxV, 3),
              'max_v_day': _dayOf(q.maxAt),
            },
      'weak_cell': weakCell,
      'insulation': insulationMohm == null
          ? null
          : {
              'median_mohm': _r(insulationMohm, 1),
              'min_mohm': _r(insulationMinMohm, 1),
              'days': insulationDays,
            },
      'battery_temp_c': tempMinC == null || tempMaxC == null
          ? null
          : {'min': tempMinC, 'max': tempMaxC},
      'dc_peak': dcPeakKw == null
          ? null
          : {
              'kw': _r(dcPeakKw, 1),
              'day': _dayOf(dcPeakAt!),
              'soc': _r(dcPeakSoc, 0),
            },
      'full_charges': _r(cycles, 1),
      'months': months.isEmpty ? null : [for (final x in months) _monthKey(x)],
      'spread_by_month': spreadByMonth.isEmpty
          ? null
          : {
              for (final x in spreadByMonth)
                _groups[x.group]: [for (final v in x.byMonth) _r(v, 1)]
            },
      'spread_trend': t == null
          ? null
          : {
              'temp': _groups[t.group],
              'from': _monthKey(t.from),
              'before': _r(t.before, 1),
              'to': _monthKey(t.to),
              'after': _r(t.after, 1),
              'grew': t.grew,
            },
      'charges': c == null
          ? null
          : {
              'count': c.count,
              'kwh': _r(c.kwh, 2),
              'exact': c.exact,
              'ac': kind(c.ac),
              'dc': kind(c.dc),
              'unknown': kind(c.unknown),
              'start_median_pct': _r(c.startMedianPct, 1),
              'to95': c.to95,
              'below20': c.below20,
              'below10': c.below10,
              'hidden': c.hidden,
              'kind_by_owner': c.kindByOwner,
              'kwh_by_month': byMonth(c.byMonth, 1),
            },
      'use_kwh_100km_by_month': byMonth(useByMonth, 1),
      'km_by_month': byMonth(kmByMonth, 0),
    };
  }

  /// Набор, свой или с сервера. Числа берутся как есть. Чего в наборе нет
  /// вовсе (сервер новее или старее), читается как «нет данных»; не той
  /// формы — исключение, пустой паспорт хуже честного отказа.
  factory BatteryPassport.fromJson(
    Map<String, dynamic> j, {
    required DateTime createdAt,
    String? vin,
    String? batteryCode,
    PassportLinkRef? link,
  }) {
    double? n(Object? v) => (v as num?)?.toDouble();
    DateTime? day(Object? v) => v == null ? null : DateTime.parse(v as String);
    PassportMonth month(Object? v) {
      final d = DateTime.parse('$v-01');
      return (year: d.year, month: d.month);
    }

    Map<String, dynamic>? sub(String k) => j[k] as Map<String, dynamic>?;
    List<Object?> list(Object? v) => (v as List?) ?? const [];
    Map<PassportMonth, double> byMonth(Object? v) => {
          for (final e in ((v as Map?) ?? const {}).entries)
            if (e.value != null) month(e.key): n(e.value)!
        };
    List<(int, double)> cells(Object? v) => [
          for (final x in list(v).cast<Map<String, dynamic>>())
            ((x['cell'] as num).toInt(), n(x['share_pct'])! / 100)
        ];
    ChargeKindSum kind(Object? v) {
      final m = v as Map<String, dynamic>?;
      return (count: (m?['count'] as int?) ?? 0, kwh: n(m?['kwh']) ?? 0);
    }

    final s = sub('spec'), m = sub('soh_measured'), q = sub('rest');
    final ins = sub('insulation'), temp = sub('battery_temp_c');
    final peak = sub('dc_peak'), t = sub('spread_trend'), c = sub('charges');
    final spread = sub('spread_by_month') ?? const {};
    return BatteryPassport(
      createdAt: createdAt,
      make: j['make'] as String?,
      model: j['model'] as String?,
      vin: vin,
      batteryCode: batteryCode,
      battery: parseBatteryInfo(j['battery']),
      spec: s == null
          ? null
          : (
              kwh: n(s['kwh'])!,
              ah: (s['ah'] as num).toInt(),
              cells: (s['cells'] as num).toInt()
            ),
      dataUntil: day(j['data_until'])?.toLocal(),
      link: link,
      fromAt: day(j['period_from']),
      fromKm: n(j['period_from_km']),
      odometerKm: n(j['odometer_km']),
      sohSteps: [
        for (final x in list(j['soh_steps']).cast<Map<String, dynamic>>())
          (ts: day(x['day'])!, km: n(x['km'])!, soh: n(x['soh'])!)
      ],
      sohMeasured: m == null
          ? null
          : (
              median: n(m['median'])!,
              min: n(m['min'])!,
              max: n(m['max'])!,
              count: (m['count'] as num).toInt(),
              lastAt: day(m['last_day'])!,
              lastCoveredPct: n(m['last_covered_pct'])!,
            ),
      rest: q == null
          ? null
          : (
              days: (q['days'] as num).toInt(),
              from: day(q['from'])!,
              to: day(q['to'])!,
              spreadMv: n(q['spread_mv'])!,
              bySoc: [
                for (var i = 0; i < 10; i++)
                  n(list(q['spread_by_soc']).elementAtOrNull(i))
              ],
              lowest: cells(q['lowest']),
              highest: cells(q['highest']),
              lowestCount: ((q['lowest_different'] as num?) ?? 0).toInt(),
              minV: n(q['min_v'])!,
              minAt: day(q['min_v_day'])!,
              maxV: n(q['max_v'])!,
              maxAt: day(q['max_v_day'])!,
            ),
      weakCell: (j['weak_cell'] as num?)?.toInt(),
      insulationMohm: n(ins?['median_mohm']),
      insulationMinMohm: n(ins?['min_mohm']),
      insulationDays: ((ins?['days'] as num?) ?? 0).toInt(),
      tempMinC: n(temp?['min']),
      tempMaxC: n(temp?['max']),
      dcPeakKw: n(peak?['kw']),
      dcPeakAt: day(peak?['day']),
      dcPeakSoc: n(peak?['soc']),
      months: [for (final x in list(j['months'])) month(x)],
      // Тёплые первыми, как в своём расчёте.
      spreadByMonth: [
        for (final g in const [3, 2, 1, 0])
          if (spread[_groups[g]] case final List<dynamic> row
              when row.any((v) => v != null))
            (group: g, byMonth: [for (final v in row) n(v)])
      ],
      spreadTrend: t == null
          ? null
          : (
              group: _groups.indexOf(t['temp'] as String),
              from: month(t['from']),
              before: n(t['before'])!,
              to: month(t['to']),
              after: n(t['after'])!,
              grew: t['grew'] as bool,
            ),
      cycles: n(j['full_charges']),
      charges: c == null
          ? null
          : (
              count: (c['count'] as num).toInt(),
              kwh: n(c['kwh']) ?? 0,
              exact: ((c['exact'] as num?) ?? 0).toInt(),
              ac: kind(c['ac']),
              dc: kind(c['dc']),
              unknown: kind(c['unknown']),
              startMedianPct: n(c['start_median_pct']),
              to95: ((c['to95'] as num?) ?? 0).toInt(),
              below20: ((c['below20'] as num?) ?? 0).toInt(),
              below10: ((c['below10'] as num?) ?? 0).toInt(),
              hidden: ((c['hidden'] as num?) ?? 0).toInt(),
              kindByOwner: ((c['kind_by_owner'] as num?) ?? 0).toInt(),
              byMonth: byMonth(c['kwh_by_month']),
            ),
      useByMonth: byMonth(j['use_kwh_100km_by_month']),
      kmByMonth: byMonth(j['km_by_month']),
    );
  }
}
