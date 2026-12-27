/// v0.2.53+252 — ЗАРЯДКИ ИЗ УЖЕ ЗАПИСАННЫХ ПОКАЗАНИЙ.
///
/// Чистые функции: ни базы, ни часов, ни потока HAL. Считают из того, что
/// лежит в базе, поэтому один и тот же вход даёт одну и ту же запись
/// сколько угодно раз, а зарядка, прошедшая при выключенной голове,
/// ничем не отличается от остальных.
///
/// ОСНОВНОЙ СЛУЧАЙ BZ5: на зарядке голова спит. Экспорт 26.11–22.12: из
/// 9 зарядок 8 прошли без приложения. Видны последний кадр остатка
/// `gb_remaining_energy_kwh` перед сном и первый после — их разница и
/// есть энергия, а время известно только границами.
/// ВТОРОЙ СЛУЧАЙ: приложение работает (BZ3 на DC, 6 из 9): кадры идут раз
/// в 30 с, время и пиковая мощность настоящие.
library;

import '../data/uuid_v5.dart';

/// Кадр остатка. [tripId] — штамп поездки у строки hal_samples.
typedef EnergyFrame = ({int id, DateTime ts, double kwh, int? tripId});

/// Поездка, какой её видит разбор зарядок.
typedef ChargeTrip = ({
  int id,
  String? uuid,
  DateTime startedAt,
  DateTime? endedAt,
  double? startSoc,
  double? endSoc,
  double? endOdometerKm,
});

/// Найденная зарядка. [firstId]/[lastId] — кадры, между которыми остаток
/// вырос: по ним читаются SOC, вид и мощность.
typedef EnergyRise = ({
  ChargeTrip trip,
  int firstId,
  int lastId,
  DateTime startedAt,
  DateTime endedAt,
  bool exact,
  double kwh,
  double startKwh,
  double endKwh,
});

/// Меньше этого — не запись: подзарядки 1,2–1,4 кВт·ч в экспортах есть, а
/// отдых батареи и шаг счёта BMS дают до 0,5.
const double kChargeMinKwh = 1.0;

/// Рост SOC между соседними поездками, с которого старая стоянка считается
/// зарядкой (отдых батареи поднимает SOC на 1–2 %).
const double kChargeMinSocPct = 3.0;

/// Батарея BZ5 и BZ3 одна и та же: 65,28 кВт·ч, 136 ячеек (подтверждено
/// данными BZ3 23.12).
const double kPackKwh = 65.28;

/// Кадр остатка приходит раз в 30 с. Пропуск длиннее — голова спала, и
/// время зарядки известно только границами.
const Duration kFrameGap = Duration(minutes: 5);

/// Пространство имён ключа. Не vehicle_id, как предлагалось в формате: у
/// головы без аккаунта (BZ3) его нет, а после привязки те же стоянки
/// получили бы другие ключи. client_uuid поездки уникален сам по себе.
const String kChargeNamespace = '5b0f6a52-7c1e-4f0b-9d3a-2e8c41b7d965';

/// Одна ли это стоянка: интервалы делят не меньше половины короткого из
/// них. Простого касания мало — часы головы перескакивают назад, и края
/// соседних зарядок могут зайти друг на друга.
bool sameStop(DateTime a0, DateTime a1, DateTime b0, DateTime b1) {
  final from = a0.isAfter(b0) ? a0 : b0, to = a1.isBefore(b1) ? a1 : b1;
  if (to.isBefore(from)) return false;
  final a = a1.difference(a0), b = b1.difference(b0);
  final short = a < b ? a : b;
  return to.difference(from) * 2 >= short;
}

String chargeUuid(String tripUuid) =>
    uuidV5(kChargeNamespace, 'charge:${tripUuid.toLowerCase()}');

/// Выбросы долой: значение вне батареи (242,2 — поле 02.12) и одиночный
/// кадр, не похожий на обоих соседей, когда сами соседи близки (после
/// пробуждения голова отдаёт один старый кадр: 25,9 → 26,6 → 25,9, поле
/// 16.12).
List<EnergyFrame> cleanEnergyFrames(List<EnergyFrame> raw) {
  final f = [
    for (final x in raw)
      if (x.kwh > 0 && x.kwh <= kPackKwh * 1.1) x
  ];
  return [
    for (var i = 0; i < f.length; i++)
      if (i == 0 ||
          i == f.length - 1 ||
          (f[i].kwh - f[i - 1].kwh).abs() <= 0.5 ||
          (f[i + 1].kwh - f[i].kwh).abs() <= 0.5 ||
          (f[i + 1].kwh - f[i - 1].kwh).abs() > 0.5)
        f[i]
  ];
}

/// Зарядки по остатку. [frames] — по порядку записи (id), не по времени:
/// после пробуждения часы головы бывают старыми (поле 11.12: 17:59 →
/// 17:05). [trips] — по времени начала. Одна стоянка — одна запись.
List<EnergyRise> findEnergyRises(
    List<EnergyFrame> frames, List<ChargeTrip> trips) {
  final f = cleanEnergyFrames(frames);
  final byId = {for (final t in trips) t.id: t};

  // Кадр в движении: строка приписана поездке и снята до её конца. Хвост
  // после конца (штамп держится ещё около двух минут) — уже стоянка.
  bool driving(EnergyFrame x) {
    final t = x.tripId == null ? null : byId[x.tripId];
    if (t == null) return x.tripId != null;
    final end = t.endedAt;
    return end == null || x.ts.isBefore(end);
  }

  // Стоянка: последний кадр в движении до неё, кадры на месте и два первых
  // кадра следующей поездки — водитель мог тронуться раньше первого кадра,
  // а подъём обязан подтвердить второй.
  final stops = <List<EnergyFrame>>[];
  var cur = <EnergyFrame>[];
  EnergyFrame? lastDrive;
  for (var i = 0; i < f.length; i++) {
    final x = f[i];
    if (!driving(x)) {
      if (cur.isEmpty && lastDrive != null) cur.add(lastDrive);
      cur.add(x);
      continue;
    }
    // Между поездками ни одного кадра на месте — голова спала всю стоянку.
    if (cur.isEmpty && lastDrive != null && lastDrive.tripId != x.tripId) {
      cur.add(lastDrive);
    }
    if (cur.isNotEmpty) {
      cur.add(x);
      if (i + 1 < f.length) cur.add(f[i + 1]);
      stops.add(cur);
      cur = [];
    }
    lastDrive = x;
  }
  if (cur.isNotEmpty) stops.add(cur);

  final out = <EnergyRise>[];
  for (final s in stops) {
    final rise = _riseIn(s);
    if (rise == null) continue;
    final r = _plugInTail(rise, f);
    final trip = _tripBefore(s.first, r.startedAt, trips, byId);
    if (trip == null) continue; // до первой поездки ключа нет
    out.add((
      trip: trip,
      firstId: r.firstId,
      lastId: r.lastId,
      startedAt: r.startedAt,
      endedAt: r.endedAt,
      exact: r.exact,
      kwh: r.kwh,
      startKwh: r.startKwh,
      endKwh: r.endKwh,
    ));
  }
  return out;
}

/// Кабель вставили, пока поездка ещё не закрылась (до 10 минут в P): эти
/// кадры приписаны ей, и рост в них уже идёт. Начало отодвигается назад по
/// неубывающим кадрам. Сам по себе такой рост зарядкой не считается — это
/// может быть спуск с рекуперацией.
_Rise _plugInTail(_Rise r, List<EnergyFrame> f) {
  var i = f.indexWhere((x) => x.id == r.firstId);
  final end = f[i];
  if (end.tripId == null) return r;
  while (i > 0 &&
      f[i - 1].tripId == end.tripId &&
      f[i - 1].kwh < f[i].kwh &&
      end.ts.difference(f[i - 1].ts).abs() < const Duration(minutes: 15)) {
    i--;
  }
  if (f[i].id == r.firstId) return r;
  return (
    firstId: f[i].id,
    lastId: r.lastId,
    startedAt: f[i].ts,
    endedAt: r.endedAt.isBefore(f[i].ts) ? f[i].ts : r.endedAt,
    exact: r.exact,
    kwh: r.kwh + end.kwh - f[i].kwh,
    startKwh: f[i].kwh,
    endKwh: r.endKwh,
  );
}

typedef _Rise = ({
  int firstId,
  int lastId,
  DateTime startedAt,
  DateTime endedAt,
  bool exact,
  double kwh,
  double startKwh,
  double endKwh,
});

/// Рост остатка внутри одной стоянки. Несколько подъёмов (зарядка, климат,
/// снова зарядка) складываются: запись одна.
_Rise? _riseIn(List<EnergyFrame> s) {
  var base = 0; // последний кадр минимума перед подъёмом
  var peak = -1; // первый кадр максимума; −1 — подъём не начался
  var total = 0.0;
  int? first, last;
  var exact = true;

  void close() {
    if (peak < 0) return;
    // Подъём, который держится на одном последнем кадре, ещё не
    // подтверждён: следующий кадр либо повторит его, либо снимет.
    final confirmed =
        peak < s.length - 1 || (peak > base + 1 && s[peak].kwh - s[peak - 1].kwh <= 0.5);
    if (confirmed) {
      total += s[peak].kwh - s[base].kwh;
      first ??= base;
      last = peak;
      for (var i = base + 1; i <= peak; i++) {
        if (s[i].ts.difference(s[i - 1].ts).abs() > kFrameGap) exact = false;
      }
    }
    base = peak;
    peak = -1;
  }

  for (var i = 1; i < s.length; i++) {
    final v = s[i].kwh;
    if (peak < 0) {
      if (v <= s[base].kwh) {
        base = i;
      } else if (v - s[base].kwh >= 0.3) {
        peak = i;
      }
    } else if (v > s[peak].kwh) {
      peak = i;
    } else if (v <= s[peak].kwh - 0.5) {
      close();
      base = i;
    }
  }
  close();
  final a = first, b = last;
  if (a == null || b == null || total < kChargeMinKwh) return null;
  final t0 = s[a].ts;
  final t1 = s[b].ts;
  return (
    firstId: s[a].id,
    lastId: s[b].id,
    startedAt: t0,
    // Часы после пробуждения могли отстать — конец не раньше начала.
    endedAt: t1.isBefore(t0) ? t0 : t1,
    exact: exact && !t1.isBefore(t0),
    kwh: total,
    startKwh: s[a].kwh,
    endKwh: s[b].kwh,
  );
}

/// Поездка перед зарядкой — основа ключа. Штамп первого кадра стоянки или
/// последняя поездка, начатая до подъёма: берётся поздняя (у короткого
/// переезда своих кадров могло не быть).
ChargeTrip? _tripBefore(EnergyFrame head, DateTime rise,
    List<ChargeTrip> trips, Map<int, ChargeTrip> byId) {
  ChargeTrip? best = head.tripId == null ? null : byId[head.tripId];
  for (final t in trips) {
    if (t.startedAt.isAfter(rise)) break;
    if (best == null || t.startedAt.isAfter(best.startedAt)) best = t;
  }
  return best?.uuid == null ? null : best;
}

/// Стоянка, на которой SOC вырос, а кадров остатка нет: старые зарядки,
/// замеры которых давно вычищены.
typedef SocRise = ({
  ChargeTrip trip,
  DateTime startedAt,
  DateTime endedAt,
  double socStart,
  double socEnd,
  double kwh,

  /// Конец поездки перед зарядкой записан. Нет — время начала зарядки
  /// ненадёжно.
  bool startKnown,
});

/// Пары, где следующая поездка началась раньше конца предыдущей (часы),
/// пропускаются: что было между ними, неизвестно.
///
/// v0.2.55+254: у поездки без конечного SOC берётся её начальный. К концу
/// он был не больше, поэтому энергия такой записи — оценка снизу. Так
/// пропадала зарядка 29.06: 13,9 → 78,8 %.
/// v0.2.58+257: время конца у такой поездки тоже ненадёжно
/// ([SocRise.startKnown]) — у той оно записано через 12,7 часа после начала.
List<SocRise> findSocRises(List<ChargeTrip> trips) {
  final out = <SocRise>[];
  for (var i = 1; i < trips.length; i++) {
    final a = trips[i - 1], b = trips[i];
    final end = a.endedAt, s0 = a.endSoc ?? a.startSoc, s1 = b.startSoc;
    if (a.uuid == null || end == null || s0 == null || s1 == null) continue;
    if (s0 <= 0 || s1 > 100 || end.isBefore(a.startedAt)) continue;
    if (b.startedAt.isBefore(end) || s1 - s0 < kChargeMinSocPct) continue;
    out.add((
      trip: a,
      startedAt: end,
      endedAt: b.startedAt,
      socStart: s0,
      socEnd: s1,
      kwh: (s1 - s0) / 100 * kPackKwh,
      startKnown: a.endSoc != null,
    ));
  }
  return out;
}

/// Вид зарядки по значениям `fh_charging_type`: 9 — AC, 11 — DC, 8 — не
/// заряжается. Ни одного — голова спала, вид неизвестен.
String chargeKind(Iterable<double> types) {
  var ac = 0, dc = 0;
  for (final t in types) {
    if (t == 9) ac++;
    if (t == 11) dc++;
  }
  if (ac == 0 && dc == 0) return 'unknown';
  return dc >= ac ? 'dc' : 'ac';
}

/// Мощность зарядки, записанная в снимок состояния.
typedef PowerPoint = ({DateTime ts, double kw});

/// Выше — только быстрая станция: бортовое зарядное устройство BZ5 и BZ3
/// больше 11 кВт не берёт. От 0,5 кВт — медленная, ниже — шум.
const double kDcMinKw = 11;
const double kAcMinKw = 0.5;

/// v0.2.54+253: вид зарядки, о которой машина ничего не сказала (замеры
/// вычищены или голова спала). Средняя мощность по границам времени может
/// быть только занижена, поэтому больше [kDcMinKw] — точно быстрая. Кроме
/// случая, когда начало ненадёжно ([startKnown], v0.2.58+257): записанное
/// позже настоящего, оно мощность завышает. Дальше —
/// точки мощности из снимков ([points], по времени). Своя точка — та, что
/// внутри границ. Нет ни одной — берётся соседняя: не раньше 5 минут до
/// начала и не позже минуты после конца, и не лежащая внутри другой
/// зарядки ([others]): вечером 06.08, 30.10 и 02.12 ночная зарядка
/// начиналась сразу после быстрой и забрала бы её мощность.
String chargeKindByPower({
  required DateTime from,
  required DateTime to,
  required double kwh,
  required List<PowerPoint> points,
  required List<({DateTime from, DateTime to})> others,
  bool startKnown = true,
}) {
  final hours = to.difference(from).inSeconds / 3600;
  if (startKnown && hours > 0 && kwh / hours > kDcMinKw) return 'dc';
  bool within(DateTime t, DateTime a, DateTime b) =>
      !t.isBefore(a) && !t.isAfter(b);
  double best(Iterable<PowerPoint> p) =>
      p.fold(0.0, (m, x) => x.kw > m ? x.kw : m);
  var kw = best(points.where((p) => within(p.ts, from, to)));
  if (kw < kAcMinKw) {
    final a = from.subtract(const Duration(minutes: 5));
    final b = to.add(const Duration(minutes: 1));
    kw = best(points.where((p) =>
        within(p.ts, a, b) &&
        !others.any((o) => within(p.ts, o.from, o.to))));
  }
  if (kw > kDcMinKw) return 'dc';
  return kw >= kAcMinKw ? 'ac' : 'unknown';
}

/// Пиковая мощность в батарею, кВт: ток (заряд отрицательный) на последнее
/// напряжение. Строки — по порядку записи.
double? chargePeakKw(Iterable<({String name, double v})> rows) {
  double? volts, best;
  for (final r in rows) {
    if (r.name == 'pack_voltage') {
      if (r.v >= 300 && r.v <= 550) volts = r.v;
    } else if (r.name == 'pack_current' && volts != null && r.v < -1) {
      final kw = -r.v * volts / 1000;
      if (best == null || kw > best) best = kw;
    }
  }
  return best;
}
