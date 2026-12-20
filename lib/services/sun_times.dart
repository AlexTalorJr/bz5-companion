// v0.2.50+249 — ВОСХОД И ЗАКАТ ДЛЯ РЕЖИМА ТЕМЫ «АВТОМАТИЧЕСКИ».
//
// Чистый Dart, без пакетов и без сети: формулы NOAA (Solar Calculator,
// Meeus) — склонение и уравнение времени, высота Солнца в момент; зенит
// 90,833° — центр диска на горизонте с рефракцией 34′ и радиусом 16′,
// высота над морем 0. Всё считается в UTC; в местное время переводит
// только тот, кто показывает (настройки), один раз.
//
// Модель для темы — одна функция: день, когда Солнце выше зенита 90,833°
// (запас высоты > 0). Восход и закат — моменты, где запас меняет знак.
// Поиск вперёд шагом, который не может перескочить пересечение: Солнце
// по высоте движется не быстрее 15° в час (0,25° в минуту), значит при
// запасе m градусов ближайшие 4·|m| минут знак не сменится; шаг не
// меньше минуты. Найденный отрезок делится пополам до 0,5 с. Отсюда
// главное свойство: состояние меняется только в момент найденного
// переключения — и в обычных сутках, и на границе полярного дня, где
// формула событий суток (часовой угол на полдень) даёт пропуски.
// Следующее переключение ищется до 400 суток.
//
// Эталон — Python astral (Apache 2.0) на тех же формулах NOAA:
// tools/sun_reference.py → test/data/sun_reference.json; допуск 2 мин
// при |широта| < 65°, 5 мин выше. tools/mirror_sun.py — построчное
// зеркало этого файла, гейт сверяет его с той же таблицей.
import 'dart:math' as math;

enum SunEventKind { sunrise, sunset }

class SunEvent {
  final SunEventKind kind;

  /// Момент события, UTC.
  final DateTime at;
  const SunEvent(this.kind, this.at);

  @override
  String toString() => '${kind.name}@${at.toIso8601String()}';
}

/// Состояние в момент: день или ночь и откуда это известно.
class SunState {
  final bool day;

  /// Ближайшее переключение после момента (UTC), null — нет в 400 сутках.
  final SunEvent? next;

  /// true — событий в соседних сутках нет: полярный день или ночь.
  final bool polar;
  const SunState({required this.day, required this.next, required this.polar});
}

class SunTimes {
  SunTimes._();

  /// Зенит восхода и заката, градусы.
  static const double zenith = 90.833;

  /// Горизонт поиска следующего переключения, сутки.
  static const int searchDays = 400;

  static double _rad(double d) => d * math.pi / 180.0;
  static double _deg(double r) => r * 180.0 / math.pi;

  /// Юлианская дата момента (UTC).
  static double _julian(DateTime utc) =>
      utc.millisecondsSinceEpoch / 86400000.0 + 2440587.5;

  /// Юлианские столетия от J2000.0.
  static double _cent(double jd) => (jd - 2451545.0) / 36525.0;

  static double _geomMeanLongSun(double t) {
    var l0 = 280.46646 + t * (36000.76983 + t * 0.0003032);
    l0 = l0 % 360.0;
    if (l0 < 0) l0 += 360.0;
    return l0;
  }

  static double _geomMeanAnomalySun(double t) =>
      357.52911 + t * (35999.05029 - 0.0001537 * t);

  static double _eccentricityEarthOrbit(double t) =>
      0.016708634 - t * (0.000042037 + 0.0000001267 * t);

  static double _sunEqOfCenter(double t) {
    final m = _rad(_geomMeanAnomalySun(t));
    return math.sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
        math.sin(2 * m) * (0.019993 - 0.000101 * t) +
        math.sin(3 * m) * 0.000289;
  }

  static double _sunApparentLong(double t) {
    final trueLong = _geomMeanLongSun(t) + _sunEqOfCenter(t);
    final omega = 125.04 - 1934.136 * t;
    return trueLong - 0.00569 - 0.00478 * math.sin(_rad(omega));
  }

  static double _obliquityCorrection(double t) {
    final seconds = 21.448 - t * (46.8150 + t * (0.00059 - t * 0.001813));
    final e0 = 23.0 + (26.0 + seconds / 60.0) / 60.0;
    final omega = 125.04 - 1934.136 * t;
    return e0 + 0.00256 * math.cos(_rad(omega));
  }

  /// Склонение Солнца, градусы.
  static double _declination(double t) {
    final e = _rad(_obliquityCorrection(t));
    final lambda = _rad(_sunApparentLong(t));
    return _deg(math.asin(math.sin(e) * math.sin(lambda)));
  }

  /// Уравнение времени, минуты.
  static double _equationOfTime(double t) {
    final epsilon = _rad(_obliquityCorrection(t));
    final l0 = _rad(_geomMeanLongSun(t));
    final e = _eccentricityEarthOrbit(t);
    final m = _rad(_geomMeanAnomalySun(t));
    var y = math.tan(epsilon / 2.0);
    y *= y;
    final eq = y * math.sin(2.0 * l0) -
        2.0 * e * math.sin(m) +
        4.0 * e * y * math.sin(m) * math.cos(2.0 * l0) -
        0.5 * y * y * math.sin(4.0 * l0) -
        1.25 * e * e * math.sin(2.0 * m);
    return _deg(eq) * 4.0;
  }

  /// Высота центра Солнца над горизонтом с учётом зенита 90,833°:
  /// > 0 — день. Для полярного дня и ночи.
  static double _elevationMargin(DateTime utc, double lat, double lon) {
    final t = _cent(_julian(utc));
    final eq = _equationOfTime(t);
    final dec = _rad(_declination(t));
    final minutes = utc.hour * 60.0 +
        utc.minute +
        utc.second / 60.0 +
        utc.millisecond / 60000.0;
    var tst = minutes + eq + 4.0 * lon;
    tst = tst % 1440.0;
    if (tst < 0) tst += 1440.0;
    final ha = _rad(tst / 4.0 - 180.0);
    final la = _rad(lat);
    var cz = math.sin(la) * math.sin(dec) + math.cos(la) * math.cos(dec) * math.cos(ha);
    cz = cz.clamp(-1.0, 1.0);
    return zenith - _deg(math.acos(cz));
  }

  /// Шаг, за который знак запаса [m] (градусы) не может смениться.
  static Duration _safeStep(double m) {
    final minutes = (4.0 * m.abs()).clamp(1.0, 360.0);
    return Duration(milliseconds: (minutes * 60000.0).round());
  }

  /// Первое пересечение зенита после [from] (не включая) и не позже
  /// [limit]; null — нет.
  static SunEvent? _nextCrossing(
      DateTime from, DateTime limit, double lat, double lon) {
    var a = from;
    var ma = _elevationMargin(a, lat, lon);
    while (a.isBefore(limit)) {
      var b = a.add(_safeStep(ma));
      if (b.isAfter(limit)) b = limit;
      final mb = _elevationMargin(b, lat, lon);
      if ((ma > 0) != (mb > 0)) {
        var lo = a, hi = b;
        while (hi.difference(lo) > const Duration(milliseconds: 500)) {
          final mid = lo.add(Duration(microseconds: hi.difference(lo).inMicroseconds ~/ 2));
          if ((_elevationMargin(mid, lat, lon) > 0) == (ma > 0)) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        return SunEvent(mb > 0 ? SunEventKind.sunrise : SunEventKind.sunset, hi);
      }
      a = b;
      ma = mb;
    }
    return null;
  }

  /// Все восходы и закаты в полуинтервале [fromUtc, toUtc). Для показа
  /// «восход, закат сегодня» вызывающий передаёт местную полночь и
  /// следующую.
  static List<SunEvent> eventsBetween(
      DateTime fromUtc, DateTime toUtc, double lat, double lon) {
    final to = toUtc.toUtc();
    final out = <SunEvent>[];
    var t = fromUtc.toUtc().subtract(const Duration(milliseconds: 1));
    while (true) {
      final e = _nextCrossing(t, to, lat, lon);
      if (e == null || !e.at.isBefore(to)) break;
      out.add(e);
      t = e.at;
    }
    return out;
  }

  /// Состояние в момент [nowUtc] и следующее переключение. В момент
  /// переключения уже новое состояние (восход в t — в t уже день).
  static SunState stateAt(DateTime nowUtc, double lat, double lon) {
    final now = nowUtc.toUtc();
    final day = _elevationMargin(now, lat, lon) > 0;
    final next = _nextCrossing(now, now.add(const Duration(days: searchDays)), lat, lon);
    final polar = _nextCrossing(now.subtract(const Duration(days: 1)),
            now.add(const Duration(days: 1)), lat, lon) ==
        null;
    return SunState(day: day, next: next, polar: polar);
  }
}
