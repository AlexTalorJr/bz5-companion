/// v0.2.54+253 — ДНЕВНЫЕ ИТОГИ БАТАРЕИ ИЗ ЗАПИСАННЫХ ПОКАЗАНИЙ.
///
/// Чистый расчёт: ни базы, ни часов, ни потока HAL. Сырые замеры живут на
/// голове несколько дней (срок хранения), поэтому каждый день сводится к
/// одной строке: разброс ячеек без нагрузки, какие ячейки бывают крайними,
/// изоляция. Строка хранится 10 лет, по ней считаются предупреждения и
/// паспорт батареи.
///
/// Строки подаются по порядку записи (id). Память не растёт с числом
/// замеров: вместо списков — счётчики по значению.
library;

/// Способ расчёта. Менять при ЛЮБОЙ правке порогов или формул ниже: дни
/// разных способов между собой не сравниваются, а сырых замеров для
/// пересчёта уже не будет. v0.2.55+254 номер не менял: запоздавшие строки
/// теперь пропускаются, а пороги и формулы прежние. На базе BZ5 это
/// 0–5 отсчётов в день, медианы те же с точностью до 0,5 мВ.
const int kBatteryCalcVersion = 1;

/// Сигналы hal_samples, из которых считается день.
const List<String> kBatteryDaySignals = [
  'cell_v_lowest', 'cell_v_highest', 'cell_idx_lowest', //
  'cell_idx_highest', 'pack_current', 'soc_precise',
  'battery_temp_bigdata', 'insulation_resistance', 'fh_charging_type',
  'odometer',
];

/// Один отсчёт в 10 секунд: чаще меняется только ток.
const Duration _step = Duration(seconds: 10);

/// Без нагрузки: ток не больше 6 А в любую сторону.
const double _restAmps = 6;

/// Насколько старым может быть показание, вошедшее в отсчёт.
const Duration _maxAgeCurrent = Duration(seconds: 10);
const Duration _maxAgeVolts = Duration(seconds: 30);
const Duration _maxAgeIndex = Duration(seconds: 60);
const Duration _maxAgeSoc = Duration(minutes: 2);
const Duration _maxAgeTemp = Duration(minutes: 5);

/// Изоляция на быстрой зарядке ниже 3 МОм у исправной машины (к батарее
/// подключена станция). Кадр вида зарядки приходит чаще раза в 2 минуты;
/// после отключения станции низкое значение держится ещё секунды.
const Duration _dcFrameLife = Duration(minutes: 5);
const Duration _dcTail = Duration(minutes: 2);

/// Строка старше предыдущих больше чем на минуту — либо запоздавшая (в
/// конце поездки и при переподключении потока голова дописывает 1–6 строк
/// с прежним временем, все в пределах двух секунд: 35 раз за месяц в базе
/// BZ5), либо часы переставили назад. Часы — когда старое время идёт
/// дальше хотя бы столько.
const Duration _lateBy = Duration(minutes: 1);
const Duration _clockBackAfter = Duration(seconds: 10);

typedef BatterySignal = ({
  int id,
  DateTime ts,
  String name,
  double v,
  int? tripId
});

/// Итог дня — в том виде, в каком он хранится и уходит в облако (§3.14).
typedef BatteryDayTotals = ({
  String day,
  int firstId,
  int samples,
  int restSamples,
  double? restSpreadMv,
  double? restSpreadMidMv,
  List<(int, double?)> restSpreadBySoc,
  double? batteryTempC,
  Map<int, int> lowestCells,
  Map<int, int> highestCells,
  double? cellMinV,
  double? cellMaxV,
  double? insulationMohm,
  double? insulationMinMohm,
  int insulationSamples,
  double? odometerKm,
});

String batteryDayKey(DateTime t) => '${t.year.toString().padLeft(4, '0')}-'
    '${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// Счётчик значений с медианой. [scale] — сколько делений в единице.
class ValueCounts {
  ValueCounts(this.scale);

  final int scale;
  final Map<int, int> _n = {};
  int count = 0;

  void add(double v, [int times = 1]) {
    if (times <= 0) return;
    _n.update((v * scale).round(), (x) => x + times, ifAbsent: () => times);
    count += times;
  }

  double? get median {
    if (count == 0) return null;
    final keys = _n.keys.toList()..sort();
    final a = (count - 1) ~/ 2, b = count ~/ 2;
    int? ka;
    var seen = 0;
    for (final k in keys) {
      seen += _n[k]!;
      if (ka == null && seen > a) ka = k;
      if (seen > b) return (ka! + k) / 2 / scale;
    }
    return null;
  }
}

class _Day {
  _Day(this.firstId);

  final int firstId;
  int lastId = 0;
  int samples = 0;
  final spread = ValueCounts(10);
  final mid = ValueCounts(10);
  final bySoc = [for (var i = 0; i < 10; i++) ValueCounts(10)];
  final temp = ValueCounts(10);
  final low = <int, int>{};
  final high = <int, int>{};

  /// Крайние напряжения — под нагрузкой тоже: разгон и зарядка.
  double? minV, maxV;
  final insulation = ValueCounts(1000);
  double? insulationMin;
  double? odometer;

  BatteryDayTotals totals(String day) => (
        day: day,
        firstId: firstId,
        samples: samples,
        restSamples: spread.count,
        restSpreadMv: spread.median,
        restSpreadMidMv: mid.median,
        restSpreadBySoc: [for (final b in bySoc) (b.count, b.median)],
        batteryTempC: temp.median,
        lowestCells: low,
        highestCells: high,
        cellMinV: minV,
        cellMaxV: maxV,
        insulationMohm: insulation.median,
        insulationMinMohm: insulationMin,
        insulationSamples: insulation.count,
        odometerKm: odometer,
      );
}

class BatteryDayCalc {
  final Map<String, _Day> _days = {};
  final Map<String, ({DateTime ts, double v})> _last = {};
  DateTime? _now;

  /// Время первой строки из прошлого; null — время идёт вперёд.
  DateTime? _backFrom;
  DateTime? _nextSample;
  DateTime? _dcUntil;
  bool _dc = false;

  /// День последней поданной строки: он ещё не закончен.
  String? get currentDay => _now == null ? null : batteryDayKey(_now!);

  /// Итоги накопленных дней. Дни без единого отсчёта ячеек не отдаются:
  /// так выглядит прошлое, от которого срок хранения оставил одну
  /// изоляцию.
  List<BatteryDayTotals> get totals => [
        for (final e in _days.entries)
          if (e.value.samples > 0) e.value.totals(e.key)
      ];

  /// Сколько последних по записи дней держать: часы головы могут на минуту
  /// уйти в другой день и вернуться, и начатый день не должен потеряться.
  static const int kept = 3;

  void dropOld() {
    final ids = [for (final d in _days.values) d.lastId]..sort();
    if (ids.length <= kept) return;
    final edge = ids[ids.length - kept];
    _days.removeWhere((_, d) => d.lastId < edge);
  }

  void add(BatterySignal s) {
    final t = s.ts;
    if (_now != null && t.isBefore(_now!.subtract(_lateBy))) {
      final from = _backFrom;
      if (from == null || t.isBefore(from)) {
        _backFrom = t;
        return;
      }
      if (t.difference(from) < _clockBackAfter) return;
      // Часы и правда переставлены: прежние показания к новым строкам не
      // относятся.
      _last.clear();
      _nextSample = null;
      _dcUntil = null;
      _dc = false;
    }
    _backFrom = null;
    _now = t;
    final day = _days.putIfAbsent(batteryDayKey(t), () => _Day(s.id))
      ..lastId = s.id;

    switch (s.name) {
      case 'insulation_resistance':
        final dc = _dcUntil;
        if (s.v <= 0 || (dc != null && t.isBefore(dc))) return;
        day.insulation.add(s.v);
        final m = day.insulationMin;
        if (m == null || s.v < m) day.insulationMin = s.v;
        return;
      case 'fh_charging_type':
        if (s.v == 11) {
          _dc = true;
          _dcUntil = t.add(_dcFrameLife);
        } else if (_dc) {
          _dc = false;
          _dcUntil = t.add(_dcTail);
        }
        return;
      case 'odometer':
        if (s.v > 0) day.odometer = s.v;
        return;
    }
    _last[s.name] = (ts: t, v: s.v);
    if (_nextSample != null && t.isBefore(_nextSample!)) return;

    final lo = _fresh('cell_v_lowest', t, _maxAgeVolts);
    final hi = _fresh('cell_v_highest', t, _maxAgeVolts);
    final amps = _fresh('pack_current', t, _maxAgeCurrent);
    if (lo == null || hi == null || amps == null) return;
    // Вне рабочих напряжений LFP и перепутанная пара — не показание.
    if (lo < 1.5 || hi > 4.5 || lo > hi) return;
    _nextSample = t.add(_step);
    day.samples++;
    if (day.minV == null || lo < day.minV!) day.minV = lo;
    if (day.maxV == null || hi > day.maxV!) day.maxV = hi;
    if (amps.abs() > _restAmps) return;

    final mv = (hi - lo) * 1000;
    day.spread.add(mv);
    final soc = _fresh('soc_precise', t, _maxAgeSoc);
    if (soc != null && soc >= 0 && soc <= 100) {
      day.bySoc[(soc ~/ 10).clamp(0, 9)].add(mv);
      if (soc >= 40 && soc <= 80) day.mid.add(mv);
    }
    final temp = _fresh('battery_temp_bigdata', t, _maxAgeTemp);
    if (temp != null && temp >= -60 && temp <= 100) day.temp.add(temp);
    _count(day.low, _fresh('cell_idx_lowest', t, _maxAgeIndex));
    _count(day.high, _fresh('cell_idx_highest', t, _maxAgeIndex));
  }

  double? _fresh(String name, DateTime t, Duration age) {
    final x = _last[name];
    return x == null || t.difference(x.ts) > age ? null : x.v;
  }

  static void _count(Map<int, int> m, double? cell) {
    final n = cell?.toInt() ?? 0;
    if (n < 1 || n > 400) return;
    m.update(n, (x) => x + 1, ifAbsent: () => 1);
  }
}
