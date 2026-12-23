/// v0.2.54+253 — ПОЧЕМУ РАСХОД ПОЕЗДКИ НЕ КАК ОБЫЧНО.
///
/// Чистый расчёт. «Обычно» — средний расход за 100 км до поездки
/// (range_estimate.dart считает запас хода так же). Причина называется,
/// только если она измерена и объясняет не меньше половины разницы.
/// Догадок нет: на экспортах BZ5 и BZ3 у большинства поездок причина не
/// находится, и тогда остаётся одно число.
///
/// Холод отдельной причиной не назван: прошлые 100 км проехали почти в ту
/// же погоду, а обогрев уже входит в климат.
library;

import '../data/trip_extra.dart';

/// Поездка для сравнения. [climateKwh] — из разбивки энергии, null — её
/// нет. [speedHist] — распределение скорости.
typedef ReasonTrip = ({
  double km,
  double kwh,
  double? climateKwh,
  List<int>? speedHist,
});

enum TripCause { climate, speed }

/// [percent] — отличие от обычного, со знаком; 0 — расход обычный.
typedef TripReason = ({int percent, List<TripCause> causes});

/// Короче — не разбирается: шаг счёта заряда даёт большую ошибку.
const double kReasonMinKm = 5;
const double _windowKm = 100;
const double _minPastKm = 20;

/// Ближе к обычному — «обычный расход».
const double _usualShare = 0.10;

/// Какая часть километров обязана иметь данные, чтобы называть причину.
const double _knownShare = 0.8;

/// [past] — прошлые поездки от новой к старой. [atlas] — расход на ровной
/// скорости, кВт·ч/100 км, по полосам 10 км/ч. [climateKw] — средняя
/// мощность климата этой машины: атлас её включает, и без вычета климат
/// вошёл бы и в причину «скорость». null — сравнивать не с чем.
TripReason? tripReason(
  ReasonTrip trip,
  List<ReasonTrip> past, {
  Map<int, double> atlas = const {},
  double climateKw = 0,
}) {
  if (trip.km < kReasonMinKm || trip.kwh <= 0) return null;
  var km = 0.0, kwh = 0.0;
  var climateKm = 0.0, climate = 0.0;
  var speedKm = 0.0, speed = 0.0;
  for (final p in past) {
    if (km >= _windowKm) break;
    if (p.km <= 0 || p.kwh <= 0) continue;
    final part = p.km <= _windowKm - km ? 1.0 : (_windowKm - km) / p.km;
    km += p.km * part;
    kwh += p.kwh * part;
    final c = p.climateKwh;
    if (c != null) {
      climateKm += p.km * part;
      climate += c * part;
    }
    final s = _expected(p.speedHist, atlas, climateKw);
    if (s != null) {
      speedKm += p.km * part;
      speed += s * p.km * part;
    }
  }
  if (km < _minPastKm) return null;
  final usual = kwh / km * 100;
  final diff = trip.kwh / trip.km * 100 - usual;
  if (diff.abs() < usual * _usualShare) {
    return (percent: 0, causes: const []);
  }
  final causes = <TripCause>[];
  void check(TripCause cause, double delta) {
    if (delta * diff > 0 && delta.abs() * 2 >= diff.abs()) causes.add(cause);
  }

  final c = trip.climateKwh;
  if (c != null && climateKm >= km * _knownShare) {
    check(TripCause.climate, (c / trip.km - climate / climateKm) * 100);
  }
  final s = _expected(trip.speedHist, atlas, climateKw);
  if (s != null && speedKm >= km * _knownShare) {
    check(TripCause.speed, s - speed / speedKm);
  }
  return (percent: (diff / usual * 100).round(), causes: causes);
}

/// Расход, какой дал бы атлас при таком распределении скорости, без
/// климата. Километры интервала — его середина на время. null — атлас
/// знает меньше [_knownShare] пути.
double? _expected(List<int>? hist, Map<int, double> atlas, double climateKw) {
  if (hist == null || atlas.isEmpty) return null;
  var path = 0.0, known = 0.0, sum = 0.0;
  for (var i = 0; i < hist.length; i++) {
    final v = (i + 0.5) * speedBinSize;
    final d = v * hist[i];
    path += d;
    // Полоса атласа 50 — это 45…55 км/ч, интервал 50…60 лежит между
    // полосами 50 и 60.
    final a = atlas[i * speedBinSize], b = atlas[(i + 1) * speedBinSize];
    final f = a != null && b != null ? (a + b) / 2 : a ?? b;
    if (f == null) continue;
    known += d;
    sum += d * (f - climateKw / v * 100);
  }
  return path > 0 && known >= path * _knownShare ? sum / known : null;
}
