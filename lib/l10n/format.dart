/// v0.2.56+255 — температура и даты на экранах: знак, округление, язык.
///
/// До +255 плюс был вписан в строки («+−4°C»), дробь отбрасывалась
/// (−4,6 показывалась как −4), диапазон через тире читался как минус
/// («-4–-1»), а месяцы в русском языке оставались английскими.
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
    return DateFormat(pattern, 'en').format(t);
  }
}
