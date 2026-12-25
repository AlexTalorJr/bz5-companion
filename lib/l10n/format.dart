/// v0.2.56+255 — температура и даты на экранах: знак, округление, язык.
///
/// До +255 плюс был вписан в строки («+−4°C»), дробь отбрасывалась
/// (−4,6 показывалась как −4), диапазон через тире читался как минус
/// («-4–-1»), а месяцы в русском языке оставались английскими.
///
/// v0.2.57+256 — единицы измерения ([U]) и длительность ([durText]) тоже
/// отсюда. До +256 «km», «kWh» и «1h 20m» были вписаны в строки экранов и
/// в русском интерфейсе стояли рядом с «км» и «кВт·ч».
library;

import 'package:intl/intl.dart';

import 'strings.dart';

/// Температура числом: «−4», «0», «12». [plus] — «+12»; у нуля знака нет.
String tempNum(num c, {int digits = 0, bool plus = false}) {
  final abs = c.abs().toStringAsFixed(digits);
  if (double.parse(abs) == 0) return abs;
  return c < 0 ? '−$abs' : (plus ? '+$abs' : abs);
}

/// Температура с единицей: «−4°C».
String tempText(num c,
        {int digits = 0, bool plus = false, String unit = '°C'}) =>
    '${tempNum(c, digits: digits, plus: plus)}$unit';

/// Диапазон через многоточие: «−4…−1°C». Одинаковые границы — одно число.
String tempRange(num lo, num hi,
    {int digits = 0, bool plus = false, String unit = '°C'}) {
  final a = tempNum(lo, digits: digits, plus: plus);
  final b = tempNum(hi, digits: digits, plus: plus);
  return a == b ? '$a$unit' : '$a…$b$unit';
}

/// Дата по образцу intl на языке приложения: «24 декабря 2026, 08:00».
/// Русские месяцы загружает main() до первого кадра; без них (тесты) —
/// английские, а не исключение.
String localDate(String pattern, DateTime t) {
  try {
    return DateFormat(pattern, S.locale == 'ru' ? 'ru' : 'en').format(t);
  } catch (_) {
    // Без загрузки данных intl знает только en_US: просто 'en' тоже
    // бросает LocaleDataException.
    return DateFormat(pattern, 'en_US').format(t);
  }
}

/// Единицы измерения на языке приложения. Экран берёт единицу только
/// отсюда: литерал в строке экрана остаётся английским в русском языке.
abstract final class U {
  static String get km => S.of('u.km');
  static String get kmh => S.of('u.kmh');
  static String get kwh => S.of('u.kwh');
  static String get kw => S.of('u.kw');
  static String get mv => S.of('u.mv');
  static String get v => S.of('u.v');
  static String get a => S.of('u.a');
  static String get ah => S.of('u.ah');
  static String get mohm => S.of('u.mohm');
  static String get nm => S.of('u.nm');
  static String get rpm => S.of('u.rpm');
  static String get whkm => S.of('u.whkm');

  /// Расход полностью и коротко, для плашек списка: «кВт·ч/100».
  static String get kwh100 => S.of('u.kwh100');
  static String get kwh100s => S.of('u.kwh100s');
  static String get h => S.of('u.h');
  static String get min => S.of('u.min');
  static String get s => S.of('u.s');
}

/// Длительность: «1 ч 20 мин», «20 мин», «45 с». [seconds] — для идущей
/// поездки, где меньше часа нужны и секунды: «20 мин 5 с».
String durText(Duration d, {bool seconds = false}) {
  final m = d.inMinutes % 60;
  final s = '${d.inSeconds % 60} ${U.s}';
  if (d.inHours > 0) return '${d.inHours} ${U.h} $m ${U.min}';
  if (m == 0) return s;
  return seconds ? '$m ${U.min} $s' : '$m ${U.min}';
}

/// Сколько осталось до конца зарядки: «4 ч 9 мин», меньше минуты словами.
/// [approx] ставит «~»: оценка по текущей мощности.
String etaText(num seconds, {bool approx = false}) => seconds < 60
    ? S.of('chg.lt1min')
    : '${approx ? '~' : ''}'
        '${durText(Duration(minutes: (seconds / 60).round()))}';
