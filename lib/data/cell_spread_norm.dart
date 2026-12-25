/// v0.2.55+254 — НОРМА РАЗБРОСА ЯЧЕЕК, ОДНА НА ВСЁ ПРИЛОЖЕНИЕ.
///
/// До этого пороги были в четырёх местах и расходились: одни и те же 25 мВ
/// на одном экране были зелёными, на другом оранжевыми. Числа Toyota и BYD
/// для этих машин в открытом доступе нет. Отраслевые источники для LFP
/// называют 20–30 мВ в покое и около 50 мВ под нагрузкой.
///
/// У краёв заряда кривая LFP крутая, и разброс там велик у исправной
/// батареи: после полной зарядки 24.12 на BZ5 было 128 мВ при 100 %, 48 при
/// 99 % и 6 при 98 %.
///
/// v0.2.57+256: у краёв оценка тоже есть. До 50 мВ — «в норме» при любом
/// заряде, больше — «полный заряд, это обычно» вместо «без оценки». На BZ5
/// за полгода больше 50 мВ было только от 97 % (максимум 175), в 90–97 %
/// и ниже 20 % ни разу. Выше [kEdgeSpreadUsualMv] замеров нет ни у кого из
/// нас: «обычно» сказать нельзя, тревожить тоже — остаётся «без оценки».
library;

/// Обычный разброс без нагрузки, мВ, включительно (паспорт, предупреждения).
const double kRestSpreadUsualMv = 30;

/// Под нагрузкой, мВ, включительно (экраны).
const double kLiveSpreadUsualMv = 50;
const double kLiveSpreadHighMv = 100;

/// У краёв заряда, мВ, включительно.
const double kEdgeSpreadUsualMv = 200;

enum SpreadLevel {
  /// Больше обычного при неизвестном заряде или у края больше виденного.
  unrated,
  usual,

  /// Больше 50 мВ, но батарея почти пустая или почти полная.
  usualLow,
  usualFull,
  raised,
  high,
}

SpreadLevel spreadLevel(num mv, double? socPct) {
  if (mv <= kLiveSpreadUsualMv) return SpreadLevel.usual;
  if (socPct == null) return SpreadLevel.unrated;
  if (socPct < 20 || socPct >= 90) {
    if (mv > kEdgeSpreadUsualMv) return SpreadLevel.unrated;
    return socPct < 20 ? SpreadLevel.usualLow : SpreadLevel.usualFull;
  }
  return mv <= kLiveSpreadHighMv ? SpreadLevel.raised : SpreadLevel.high;
}
