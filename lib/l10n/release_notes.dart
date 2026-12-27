/// v0.2.57+256 — «ЧТО НОВОГО»: список изменений по версиям, свежая сверху.
///
/// Окна «после обновления» нет намеренно: на голове приложение удаляют и
/// ставят заново, и какая версия была до этого, узнать нельзя. Поэтому
/// человек сам смотрит, с какого места для него начинается новое.
///
/// Верхняя запись — всегда текущая версия (тест news_256_test). Пишется то,
/// что видно человеку; внутренние правки сюда не попадают.
library;

import 'strings.dart';

class ReleaseNote {
  final String version;
  final DateTime date;
  final List<String> _en;
  final List<String> _ru;
  const ReleaseNote._(this.version, this.date, this._en, this._ru);

  List<String> get items => S.locale == 'ru' ? _ru : _en;
}

final List<ReleaseNote> kReleaseNotes = [
  ReleaseNote._('0.2.58', DateTime(2026, 12, 28), const [
    'Fast charging: time to 80% and a note when a cold battery slows it down.',
    'Fast charging is priced by its own tariff, the home price is used when '
        'there is no other.',
    'Tariffs are also kept in the cloud and are the same on the car and on '
        'the phone. Without an account they stay on the device.',
    'A trip shows its usual cell spread instead of a momentary peak.',
  ], const [
    'Быстрая зарядка: время до 80 % и пояснение, когда её замедляет холодная '
        'батарея.',
    'Быстрая зарядка считается по своему тарифу, домашняя цена берётся, '
        'когда другой нет.',
    'Тарифы хранятся и в облаке, на машине и телефоне они одинаковые. Без '
        'аккаунта остаются на устройстве.',
    'У поездки показан обычный разброс ячеек, а не пик на мгновение.',
  ]),
  ReleaseNote._('0.2.57', DateTime(2026, 12, 25), const [
    'Units follow the language of the app: km and kWh in English, км and '
        'кВт·ч in Russian.',
    'Clearer texts all over the app, outdated hints are gone.',
    'Right after a full charge a larger cell spread is explained as usual.',
    'This list of changes.',
  ], const [
    'Единицы на языке приложения: км, кВт·ч и мВ вместо km, kWh и mV.',
    'Тексты по всему приложению стали понятнее, устаревшие подсказки убраны.',
    'Сразу после полной зарядки больший разброс ячеек объясняется как '
        'обычный.',
    'Этот список изменений.',
  ]),
  ReleaseNote._('0.2.56', DateTime(2026, 12, 25), const [
    'Temperatures below zero are shown correctly on every screen.',
    'The battery passport is easier to find: it is on the vehicle screen, '
        'on the battery tab and in the settings.',
    'After the first trip the app offers to keep the history in the cloud.',
  ], const [
    'Температура ниже нуля показывается правильно на всех экранах.',
    'Паспорт батареи проще найти: он на экране автомобиля, на вкладке '
        '«Батарея» и в настройках.',
    'После первой поездки приложение предлагает хранить историю в облаке.',
  ]),
  ReleaseNote._('0.2.55', DateTime(2026, 12, 24), const [
    'The battery passport can be shared by link and QR code. The link works '
        'for 30 days and can be turned off.',
    'One rule for the cell spread on all screens.',
  ], const [
    'Паспортом батареи можно поделиться по ссылке и QR-коду. Ссылка '
        'действует 30 дней, её можно отключить.',
    'Одно правило для разброса ячеек на всех экранах.',
  ]),
  ReleaseNote._('0.2.54', DateTime(2026, 12, 23), const [
    'Battery passport: a PDF about capacity, cells, charging and '
        'consumption.',
  ], const [
    'Паспорт батареи: PDF о ёмкости, ячейках, зарядках и расходе.',
  ]),
  ReleaseNote._('0.2.53', DateTime(2026, 12, 23), const [
    'Charge log: every charge with its energy, power, price and losses.',
    'Several tariffs: home, night, fast charger.',
    'Sign-up on the car screen with an email and a code, no password.',
  ], const [
    'Журнал зарядок: энергия, мощность, цена и потери каждой зарядки.',
    'Несколько тарифов: дом, ночь, быстрая станция.',
    'Регистрация прямо на экране машины по email и коду, без пароля.',
  ]),
  ReleaseNote._('0.2.52', DateTime(2026, 12, 22), const [
    'Range is based on your consumption over the last 100 km.',
    'Remaining energy in the battery is shown next to the range.',
    'The price of energy has a start date: old trips keep their price.',
    'Known car faults are named in words.',
  ], const [
    'Запас хода считается по вашему расходу за последние 100 км.',
    'Рядом с запасом хода показан остаток энергии в батарее.',
    'У цены энергии есть дата начала: старые поездки сохраняют свою цену.',
    'Известные неисправности машины названы словами.',
  ]),
  ReleaseNote._('0.2.51', DateTime(2026, 12, 22), const [
    'An interrupted restore from the cloud continues by itself.',
  ], const [
    'Прерванное восстановление из облака продолжается само.',
  ]),
  ReleaseNote._('0.2.50', DateTime(2026, 12, 20), const [
    'Light theme. It can switch by itself at sunrise and sunset.',
  ], const [
    'Светлая тема. Может включаться сама по восходу и закату.',
  ]),
  ReleaseNote._('0.2.44', DateTime(2026, 11, 30), const [
    'On AC charging the app shows how much power reaches the battery and '
        'how much the car uses itself.',
    'A trip goes to the cloud while you are still driving.',
  ], const [
    'На зарядке от сети видно, сколько мощности доходит до батареи и '
        'сколько берёт сама машина.',
    'Поездка уходит в облако ещё в дороге.',
  ]),
  ReleaseNote._('0.2.39', DateTime(2026, 11, 25), const [
    'Energy stored while parked, even if the car screen was asleep.',
  ], const [
    'Энергия, запасённая за стоянку, даже если экран машины спал.',
  ]),
];
