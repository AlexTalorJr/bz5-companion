/// v0.2.54+253: поля таблицы battery_days, лежащие как JSON. Испорченное
/// поле читается как пустое.
library;

import 'dart:convert';

import 'database.dart';

extension BatteryDayView on BatteryDay {
  /// Десять интервалов заряда: число отсчётов и медиана, мВ.
  List<(int, double?)> get bySoc => decodeBySoc(restSpreadBySoc);

  Map<int, int> get lowest => decodeCells(lowestCells);
  Map<int, int> get highest => decodeCells(highestCells);

  /// Отсчётов без нагрузки при заряде 40–80 %.
  int get midSamples =>
      [for (final (n, _) in bySoc.skip(4).take(4)) n].fold(0, (a, b) => a + b);
}

String encodeBySoc(List<(int, double?)> v) =>
    jsonEncode([for (final (n, m) in v) [n, m]]);

List<(int, double?)> decodeBySoc(String? s) {
  final out = List<(int, double?)>.filled(10, (0, null));
  if (s == null) return out;
  try {
    final raw = jsonDecode(s) as List;
    for (var i = 0; i < 10 && i < raw.length; i++) {
      final p = raw[i] as List;
      out[i] = ((p[0] as num).toInt(), (p[1] as num?)?.toDouble());
    }
  } catch (_) {
    return List<(int, double?)>.filled(10, (0, null));
  }
  return out;
}

String encodeCells(Map<int, int> v) =>
    jsonEncode({for (final e in v.entries) '${e.key}': e.value});

Map<int, int> decodeCells(String? s) {
  if (s == null) return const {};
  try {
    return {
      for (final e in (jsonDecode(s) as Map<String, dynamic>).entries)
        int.parse(e.key): (e.value as num).toInt()
    };
  } catch (_) {
    return const {};
  }
}
