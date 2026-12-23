/// v0.2.53+252 — НАЗВАНИЯ НЕИСПРАВНОСТЕЙ ПО `mIssueId`.
///
/// Единственное место с таблицей; экраны только читают. Источник — разбор
/// системных приложений машины bZ5 (Друг 3, 23.12.2026, документ проекта
/// `mIssueId_table_bZ5.md`): номер — место сигнала приборной панели в
/// списке. Подтверждено экраном машины: 18 — PCS, 20 — LDA (выход из
/// полосы).
///
/// ТАБЛИЦА СНЯТА С BZ5. На BZ3 прошивка другая и порядок сигналов
/// неизвестен, поэтому там — только номер ([carIssueInfo] с
/// `tableApplies: false`).
library;

import '../l10n/strings.dart';

/// Сообщения, а не неисправности: холодная батарея, рекуперация
/// ограничена, подогрев батареи, двери, багажник, капот.
const Set<int> _notices = {6, 13, 38, 43, 44, 45, 46};

/// Отметить «известной» нельзя: тормоза, руль, подушки, остановка системы
/// EV, перегрев батареи. Такая строка обязана тревожить каждый раз.
const Set<int> _neverKnown = {2, 3, 5, 14, 24, 26, 27, 29, 31, 32, 35, 47};

const Map<int, ({String ru, String en})> _names = {
  0: (
    ru: 'Неисправность Brakehold. Снимается нажатием на тормоз. Обратитесь к дилеру',
    en: 'Brakehold fault. Press the brake pedal to clear. Contact the dealer',
  ),
  1: (
    ru: 'Неисправность Brakehold. Обратитесь к дилеру',
    en: 'Brakehold fault. Contact the dealer',
  ),
  2: (
    ru: 'Низкое тормозное усилие. Остановитесь в безопасном месте, см. руководство',
    en: 'Low braking force. Stop in a safe place, see the manual',
  ),
  3: (
    ru: 'Из-за неисправности тормозное усилие снижено. Остановитесь в безопасном месте, см. руководство',
    en: 'Braking force reduced by a fault. Stop in a safe place, see the manual',
  ),
  4: (
    ru: 'Неисправность системы EV, мощность снижена. Обратитесь к дилеру',
    en: 'EV system fault, power reduced. Contact the dealer',
  ),
  5: (
    ru: 'Неисправность системы зарядки 12 В. Безопасно остановитесь, см. руководство',
    en: '12 V charging system fault. Stop safely, see the manual',
  ),
  6: (
    ru: 'Низкая температура тяговой батареи, мощность снижена',
    en: 'Traction battery is cold, power reduced',
  ),
  7: (
    ru: 'Перегрев системы EV, мощность снижена',
    en: 'EV system overheated, power reduced',
  ),
  8: (
    ru: 'Неисправность системы EV. Обратитесь к дилеру',
    en: 'EV system fault. Contact the dealer',
  ),
  9: (
    ru: 'Мощность снижена',
    en: 'Power reduced',
  ),
  10: (
    ru: 'Заслонка решётки не инициализирована, отмените режим обслуживания',
    en: 'Grille shutter not initialised, cancel maintenance mode',
  ),
  11: (
    ru: 'Неисправность активной решётки. Обратитесь к дилеру',
    en: 'Active grille fault. Contact the dealer',
  ),
  12: (
    ru: 'Неисправность системы приоритета тормоза. Обратитесь к дилеру',
    en: 'Brake override system fault. Contact the dealer',
  ),
  13: (
    ru: 'Рекуперация ограничена. Для замедления нажимайте на тормоз',
    en: 'Regeneration limited. Use the brake pedal to slow down',
  ),
  14: (
    ru: 'Неисправность ABS. Обратитесь к дилеру',
    en: 'ABS fault. Contact the dealer',
  ),
  15: (
    ru: 'Неисправность контроля слепых зон (BSM)',
    en: 'Blind spot monitor (BSM) fault',
  ),
  16: (
    ru: 'Неисправность камеры ассистентов. Обратитесь к дилеру',
    en: 'Driver assist camera fault. Contact the dealer',
  ),
  17: (
    ru: 'Камера ассистентов недоступна, см. руководство',
    en: 'Driver assist camera unavailable, see the manual',
  ),
  18: (
    ru: 'Неисправность системы предотвращения столкновений (PCS). Обратитесь к дилеру',
    en: 'Pre-collision system (PCS) fault. Contact the dealer',
  ),
  19: (
    ru: 'Неисправность удержания в полосе (LDA). Обратитесь к дилеру',
    en: 'Lane keeping (LDA) fault. Contact the dealer',
  ),
  20: (
    ru: 'Неисправность предупреждения о выходе из полосы (LDA). Обратитесь к дилеру',
    en: 'Lane departure alert (LDA) fault. Contact the dealer',
  ),
  21: (
    ru: 'Сбой системы вспомогательной батареи. Обратитесь к дилеру',
    en: 'Auxiliary battery system fault. Contact the dealer',
  ),
  22: (
    ru: 'Неисправность датчика батареи 12 В. Обратитесь к дилеру',
    en: '12 V battery sensor fault. Contact the dealer',
  ),
  23: (
    ru: 'Неисправность электронного стояночного тормоза',
    en: 'Electronic parking brake fault',
  ),
  24: (
    ru: 'Неисправность усилителя руля, усиление слабое. Обратитесь к дилеру',
    en: 'Power steering fault, weak assist. Contact the dealer',
  ),
  25: (
    ru: 'Неисправность усилителя руля. Обратитесь к дилеру',
    en: 'Power steering fault. Contact the dealer',
  ),
  26: (
    ru: 'Низкое тормозное усилие. Обратитесь к дилеру',
    en: 'Low braking force. Contact the dealer',
  ),
  27: (
    ru: 'Неисправность сети автомобиля. Безопасно остановитесь и свяжитесь с дилером',
    en: 'Vehicle network fault. Stop safely and contact the dealer',
  ),
  28: (
    ru: 'Неисправность люка',
    en: 'Sunroof fault',
  ),
  29: (
    ru: 'Неисправность подушек безопасности (SRS). Обратитесь к дилеру',
    en: 'Airbag (SRS) fault. Contact the dealer',
  ),
  30: (
    ru: 'Неисправность контроля давления в шинах (TPWS). Обратитесь к дилеру',
    en: 'Tyre pressure monitor (TPWS) fault. Contact the dealer',
  ),
  31: (
    ru: 'Неисправность переключения передач, движение невозможно',
    en: 'Gear shift fault, the car cannot be driven',
  ),
  32: (
    ru: 'Неисправность переключения передач, переключить нельзя. Доедьте до безопасного места и остановитесь',
    en: 'Gear shift fault, cannot change gear. Drive to a safe place and stop',
  ),
  33: (
    ru: 'Неисправность кнопки P. На стоянке включайте электронный ручник, см. руководство',
    en: 'P button fault. Use the electronic parking brake when parked, see the manual',
  ),
  34: (
    ru: 'Неисправность переключения передач, см. руководство',
    en: 'Gear shift fault, see the manual',
  ),
  35: (
    ru: 'Неисправность системы EV, система остановлена. Остановитесь в безопасном месте',
    en: 'EV system fault, system stopped. Stop in a safe place',
  ),
  36: (
    ru: 'Неисправность системы EV, см. руководство',
    en: 'EV system fault, see the manual',
  ),
  37: (
    ru: 'Неисправность терморегулирования климата. Обратитесь к дилеру',
    en: 'Climate thermal management fault. Contact the dealer',
  ),
  38: (
    ru: 'Подогрев батареи, питание климата временно ограничено',
    en: 'Battery heating, climate power temporarily limited',
  ),
  39: (
    ru: 'Заслонка решётки не инициализирована, отмените режим обслуживания',
    en: 'Grille shutter not initialised, cancel maintenance mode',
  ),
  40: (
    ru: 'RESOLVER NOT ADJUSTED (в прошивке без перевода)',
    en: 'RESOLVER NOT ADJUSTED (untranslated in the firmware)',
  ),
  41: (
    ru: 'Неисправность помощи при трогании. Обратитесь к дилеру',
    en: 'Hill start assist fault. Contact the dealer',
  ),
  42: (
    ru: 'Неисправность системы EV. Не буксируйте автомобиль',
    en: 'EV system fault. Do not tow the car',
  ),
  43: (
    ru: 'Дверь закрыта неплотно',
    en: 'A door is not closed',
  ),
  44: (
    ru: 'Двери разблокированы, заблокируйте',
    en: 'Doors are unlocked, lock them',
  ),
  45: (
    ru: 'Багажник закрыт неплотно',
    en: 'The boot is not closed',
  ),
  46: (
    ru: 'Капот закрыт неплотно',
    en: 'The bonnet is not closed',
  ),
  47: (
    ru: 'Перегрев тяговой батареи. Безопасно остановитесь и отойдите от автомобиля',
    en: 'Traction battery overheated. Stop safely and move away from the car',
  ),
  48: (
    ru: 'Перегрев камеры ассистентов, ассистенты недоступны. Дождитесь остывания',
    en: 'Driver assist camera overheated, assistance unavailable. Wait until it cools down',
  ),
  49: (
    ru: 'Самообучение VCU не удалось',
    en: 'VCU self-learning failed',
  ),
};

/// Что показать по номеру. Неизвестный номер — неисправность без названия.
typedef CarIssueInfo = ({String? name, bool fault, bool canBeKnown});

CarIssueInfo carIssueInfo(String id, {required bool tableApplies}) {
  final n = tableApplies ? int.tryParse(id) : null;
  final t = _names[n];
  if (n == null || t == null) {
    return (name: null, fault: true, canBeKnown: true);
  }
  return (
    name: S.locale == 'ru' ? t.ru : t.en,
    fault: !_notices.contains(n),
    canBeKnown: !_neverKnown.contains(n),
  );
}

/// Короткое название для карточки: до совета («Обратитесь к дилеру»).
String carIssueShort(String id, {required bool tableApplies}) {
  final name = carIssueInfo(id, tableApplies: tableApplies).name;
  if (name == null) {
    return S.of('status.issue.code').replaceFirst('{id}', id);
  }
  final dot = name.indexOf('. ');
  return dot < 0 ? name : name.substring(0, dot);
}
