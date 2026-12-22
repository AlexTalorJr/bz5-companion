/// v0.2.52+251 — РАСХОД ДЛЯ ЗАПАСА ХОДА: ПОСЛЕДНИЕ 100 КМ.
///
/// До +251 первые пять минут поездки запас считался по постоянной
/// 144 Вт·ч/км, дальше — только по текущей поездке. Экспорт 22.12
/// (BZ5, 26.11–22.12, 90 точек, сравнение с расходом на следующих
/// 50 км): постоянная завышала запас всегда, в среднем на 50 %, средний
/// расход за последние 100 км ошибался на 8 %. Наружная температура и
/// резина входят в эти километры сами, отдельной поправки нет.
///
/// Чистый расчёт: ни HAL, ни OBD2 не знает (AA2). Обе службы держат свою
/// копию истории из [AppDatabase.watchRecentDrives].
library;

/// Закрытая поездка для расчёта: километры и потраченная энергия.
typedef DriveSpend = ({double km, double kwh});

class RangeEstimate {
  RangeEstimate._();

  /// Окно, км.
  static const double windowKm = 100;

  /// Меньше этого пути истории нет — остаётся постоянная службы.
  static const double minKm = 20;

  /// Средний расход за последние [windowKm], кВт·ч на 100 км. Начинает с
  /// текущей поездки ([km]/[kwh], null — её ещё нет или она не
  /// измерена), дальше [past] от новой к старой; последняя вошедшая
  /// поездка берётся частью, чтобы окно было ровно [windowKm] и число не
  /// прыгало. null — пути меньше [minKm] или значение вне 5…50.
  static double? consumption(List<DriveSpend> past, {double? km, double? kwh}) {
    var d = 0.0;
    var e = 0.0;
    void add(double k, double w) {
      final left = windowKm - d;
      if (k <= 0 || w <= 0 || left <= 0) return;
      final part = k <= left ? 1.0 : left / k;
      d += k * part;
      e += w * part;
    }

    if (km != null && kwh != null) add(km, kwh);
    for (final t in past) {
      if (d >= windowKm) break;
      add(t.km, t.kwh);
    }
    if (d < minKm) return null;
    final c = e / d * 100;
    return (c > 5 && c < 50) ? c : null;
  }
}
