/// v0.2.55+254 — КОД БАТАРЕИ: ДАТА ВЫПУСКА И ТИП.
///
/// Машина отдаёт код батареи: 24 знака по GB/T 34014. Знак 5 — химия,
/// знаки 15–17 — дата выпуска, 18–24 — серийный номер. Сам код опознаёт
/// машину, как VIN: он остаётся на голове и печатается в PDF только по
/// выключателю вместе с VIN. Дальше уходят только дата и тип.
library;

/// Что из кода можно показывать всем. Чего прочитать не удалось — null.
typedef BatteryInfo = ({DateTime? made, String? type});

/// Дата в виде, в каком её ждут сервер (`battery.made`) и поездка.
String? batteryMadeDay(BatteryInfo? b) {
  final d = b?.made;
  if (d == null) return null;
  return '${d.year}-${'${d.month}'.padLeft(2, '0')}-'
      '${'${d.day}'.padLeft(2, '0')}';
}

/// Тело `battery` запроса §4.5 и поля `bat` в `trips.extra`. null — ничего
/// не известно.
Map<String, String?>? batteryInfoJson(BatteryInfo? b) =>
    b == null || (b.made == null && b.type == null)
        ? null
        : {'made': batteryMadeDay(b), 'type': b.type};

/// Обратное чтение. Чужие значения отбрасываются: сервер за неверную дату
/// или тип отвечает 400, и ссылка не создалась бы.
BatteryInfo? parseBatteryInfo(Object? m) {
  if (m is! Map) return null;
  final day = m['made'], type = m['type'];
  final made = day is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)
      ? DateTime.tryParse(day)
      : null;
  final t = type is String && kBatteryTypes.contains(type) ? type : null;
  return made == null && t == null ? null : (made: made, type: t);
}

/// Типы, которые принимает сервер.
const Set<String> kBatteryTypes = {
  'LFP', 'NCM', 'LMO', 'LCO', 'LTO', 'NiMH', 'other', //
};

class BatteryCode {
  const BatteryCode._(this.code, this.info);

  /// Все 24 знака.
  final String code;
  final BatteryInfo info;

  static const Map<String, String> _types = {
    'A': 'NiMH',
    'B': 'LFP',
    'C': 'LMO',
    'D': 'LCO',
    'E': 'NCM',
    'F': 'other', // суперконденсатор
    'G': 'LTO',
    'Z': 'other',
  };

  /// Буквы дат: без I, O, Q, U, Z.
  static const String _letters = 'ABCDEFGHJKLMNPRSTVWXY';

  static final RegExp _shape = RegExp(r'(?<![0-9A-Z])[0-9A-Z]{24}(?![0-9A-Z])');

  /// null — в строке нет ровно одного кода из 24 знаков. Дата или тип,
  /// которых в стандарте нет, остаются null: лучше промолчать, чем
  /// напечатать покупателю догадку.
  static BatteryCode? parse(String raw, {DateTime? now}) {
    final found = _shape.allMatches(raw).map((m) => m[0]!).toSet();
    if (found.length != 1) return null;
    final c = found.single;
    return BatteryCode._(c, (
      made: _date(c.substring(14, 17), now ?? DateTime.now()),
      type: _types[c[4]],
    ));
  }

  static DateTime? _date(String s, DateTime now) {
    final y = _letters.indexOf(s[0]);
    // До 2020 — цифра последнего знака года; сервер берёт с 2018.
    final year = y >= 0
        ? 2020 + y
        : s[0] == '8' || s[0] == '9'
            ? 2010 + int.parse(s[0])
            : null;
    final month = _number(s[1]);
    final day = s[2] == '0' ? 31 : _number(s[2]);
    if (year == null || month == null || day == null || month > 12) {
      return null;
    }
    final d = DateTime(year, month, day);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    return d.month != month || d.isAfter(tomorrow) ? null : d;
  }

  /// 1–9, дальше буквы: A — 10.
  static int? _number(String c) {
    final n = int.tryParse(c);
    if (n != null) return n == 0 ? null : n;
    final i = _letters.indexOf(c);
    return i < 0 ? null : 10 + i;
  }
}
