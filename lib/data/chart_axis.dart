/// v0.2.57+256 — ШАГ И ПОДПИСИ ОСИ.
///
/// Шаг «четверть диапазона» попадал на произвольные числа, а fl_chart
/// всегда добавляет к ним подписи обоих концов оси. У края стояли две
/// подписи вплотную («3262» поверх «3260»). Здесь шаг круглый, а подпись
/// вне шага не рисуется.
library;

import 'dart:math' as math;

/// Круглый шаг (1, 2 или 5 на степень десяти), который делит [range] на
/// две–пять частей. Пустой или неверный диапазон — 1.
double niceStep(double range) {
  if (!range.isFinite || range <= 0) return 1;
  final raw = range / 5;
  final base = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final k = raw / base;
  // Допуск: 0,2 / 0,1 в двоичных дробях чуть больше двух.
  const eps = 1e-9;
  return (k <= 1 + eps
          ? 1
          : k <= 2 + eps
              ? 2
              : k <= 5 + eps
                  ? 5
                  : 10) *
      base;
}

/// Подпись деления или null, если [v] не кратно шагу (конец оси).
String? stepLabel(double v, double step) {
  final n = v / step;
  if ((n - n.round()).abs() > 1e-6) return null;
  final digits = step >= 1 ? 0 : (-math.log(step) / math.ln10).ceil();
  final s = v.toStringAsFixed(digits);
  return double.parse(s) == 0 ? (0.0).toStringAsFixed(digits) : s;
}
