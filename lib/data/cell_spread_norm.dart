/// v0.2.55+254 — НОРМА РАЗБРОСА ЯЧЕЕК, ОДНА НА ВСЁ ПРИЛОЖЕНИЕ.
///
/// До этого пороги были в четырёх местах и расходились: одни и те же 25 мВ
/// на одном экране были зелёными, на другом оранжевыми. Числа Toyota и BYD
/// для этих машин в открытом доступе нет. Отраслевые источники для LFP
/// называют 20–30 мВ в покое и около 50 мВ под нагрузкой.
///
/// У краёв заряда кривая LFP крутая, и разброс там велик у исправной
/// батареи: после полной зарядки 24.12 на BZ5 было 128 мВ при 100 %, 48 при
/// 99 % и 6 при 98 %. Поэтому ниже 20 % и от 90 % оценки нет, только число.
library;

/// Обычный разброс без нагрузки, мВ, включительно (паспорт, предупреждения).
const double kRestSpreadUsualMv = 30;

/// Под нагрузкой, мВ, включительно (экраны).
const double kLiveSpreadUsualMv = 50;
const double kLiveSpreadHighMv = 100;

enum SpreadLevel {
  /// Заряд у края или неизвестен: разброс ни о чём не говорит.
  unrated,
  usual,
  raised,
  high,
}

SpreadLevel spreadLevel(num mv, double? socPct) {
  if (socPct == null || socPct < 20 || socPct >= 90) {
    return SpreadLevel.unrated;
  }
  if (mv <= kLiveSpreadUsualMv) return SpreadLevel.usual;
  return mv <= kLiveSpreadHighMv ? SpreadLevel.raised : SpreadLevel.high;
}
