// v0.2.50+249 — восход и закат (lib/services/sun_times.dart) против
// эталона Python astral (test/data/sun_reference.json, собран
// tools/sun_reference.py). Та же таблица сверяется с зеркалом в гейте
// (tools/mirror_sun.py, часть DV).
//
// Таблица: восемь городов (Минск UTC+3, Лондон UTC+0 с DST, Нью-Йорк
// UTC−5, Сидней UTC+11 летом, Сингапур, Рейкьявик, Тромсё и Мурманск за
// полярным кругом) × равноденствия, солнцестояния, 29.02.2028, 31.12 и
// 01.01, дни перехода DST. Окно суток — местная полночь и следующая, в
// UTC; моменты состояния — местные 00:00:00 и 23:59:59 и ±10 минут от
// событий. Допуск: 2 мин при |широта| < 65°, 5 мин выше; первое событие
// после полярного дня или ночи — вид и сутки (до 36 ч). Сутки касания
// горизонта (grazing: запас высоты в полдень или полночь < 0,35°) —
// только день или ночь: там разные формулы честно расходятся, было ли
// Солнце над горизонтом последнюю минуту. Их согласованность держит тест
// свойства: состояние меняется только в момент следующего переключения.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bz5_companion/services/sun_times.dart';

DateTime? _p(Object? s) => s == null ? null : DateTime.parse(s as String);

void main() {
  final ref = jsonDecode(File('test/data/sun_reference.json').readAsStringSync())
      as Map<String, dynamic>;
  final days = (ref['days'] as List).cast<Map<String, dynamic>>();
  final states = (ref['states'] as List).cast<Map<String, dynamic>>();

  test('таблица на месте: 8 городов, не меньше 180 суток и 1000 моментов', () {
    expect(days.map((d) => d['city']).toSet().length, 8);
    expect(days.length, greaterThanOrEqualTo(180));
    expect(states.length, greaterThanOrEqualTo(1000));
  });

  test('восход и закат каждых местных суток совпадают с astral', () {
    final bad = <String>[];
    for (final c in days) {
      if (c['grazing'] == true) continue;
      final lat = (c['lat'] as num).toDouble(), lon = (c['lon'] as num).toDouble();
      final tol = Duration(seconds: lat.abs() < 65 ? 120 : 300);
      final ev = SunTimes.eventsBetween(_p(c['from'])!, _p(c['to'])!, lat, lon);
      for (final k in SunEventKind.values) {
        final got = ev.where((e) => e.kind == k).toList();
        final want = _p(c[k.name]);
        if (want == null) {
          if (got.isNotEmpty) bad.add('${c['city']} ${c['date']} ${k.name}: лишнее ${got.first}');
        } else if (got.length != 1 || got.first.at.difference(want).abs() > tol) {
          bad.add('${c['city']} ${c['date']} ${k.name}: ждали $want, есть $got');
        }
      }
    }
    expect(bad, isEmpty);
  });

  test('день или ночь и следующее переключение совпадают с astral', () {
    final bad = <String>[];
    for (final s in states) {
      final lat = (s['lat'] as num).toDouble(), lon = (s['lon'] as num).toDouble();
      final st = SunTimes.stateAt(_p(s['at'])!, lat, lon);
      if (st.day != s['day']) bad.add('${s['city']} ${s['at']}: day ${st.day}');
      if (s['grazing'] == true) continue;
      final kind = s['next_kind'];
      if (kind == null) {
        if (st.next != null) bad.add('${s['city']} ${s['at']}: next ${st.next}');
        continue;
      }
      final tol = s['marginal'] == true
          ? const Duration(hours: 36)
          : Duration(seconds: lat.abs() < 65 ? 120 : 300);
      if (st.next == null ||
          st.next!.kind.name != kind ||
          st.next!.at.difference(_p(s['next_at'])!).abs() > tol) {
        bad.add('${s['city']} ${s['at']}: next ${st.next} != $kind@${s['next_at']}');
      }
    }
    expect(bad, isEmpty);
  });

  test('граница ±1 с: до события — прежнее состояние, в момент и после — новое', () {
    for (final c in days) {
      if (c['grazing'] == true) continue;
      final lat = (c['lat'] as num).toDouble(), lon = (c['lon'] as num).toDouble();
      for (final e in SunTimes.eventsBetween(_p(c['from'])!, _p(c['to'])!, lat, lon)) {
        final after = e.kind == SunEventKind.sunrise;
        final before = SunTimes.stateAt(e.at.subtract(const Duration(seconds: 1)), lat, lon);
        final at = SunTimes.stateAt(e.at, lat, lon);
        final plus = SunTimes.stateAt(e.at.add(const Duration(seconds: 1)), lat, lon);
        expect(before.day, !after, reason: '${c['city']} $e −1 с');
        expect(at.day, after, reason: '${c['city']} $e в момент');
        expect(plus.day, after, reason: '${c['city']} $e +1 с');
        // До события ближайшее переключение — оно само (бисекция с другой
        // стартовой точки — в пределах 1 с).
        expect(before.next, isNotNull, reason: '${c['city']} $e следующее');
        expect(before.next!.at.difference(e.at).inMilliseconds.abs(),
            lessThanOrEqualTo(1000),
            reason: '${c['city']} $e следующее');
      }
    }
  });

  test('свойство: состояние меняется только в момент следующего переключения',
      () {
    // За полярным кругом и у него, оба полушария, весь 2026 год по часу —
    // границы полярного дня и ночи внутри.
    final bad = <String>[];
    for (final lat in [66.6, 69.65, 72.0, 78.0, -68.0, -80.0]) {
      var t = DateTime.utc(2026, 1, 1);
      var st = SunTimes.stateAt(t, lat, 20.0);
      while (t.isBefore(DateTime.utc(2027, 1, 1))) {
        final t2 = t.add(const Duration(hours: 1));
        final s2 = SunTimes.stateAt(t2, lat, 20.0);
        if (s2.day != st.day) {
          final n = st.next;
          if (n == null ||
              n.at.isBefore(t) ||
              n.at.isAfter(t2.add(const Duration(seconds: 1)))) {
            bad.add('$lat $t → $t2: ${st.day}→${s2.day}, next ${st.next}');
          }
        }
        t = t2;
        st = s2;
      }
    }
    expect(bad, isEmpty);
  });

  test('полярные сутки: события нет, состояние по высоте Солнца', () {
    // Тромсё, 21.06 — полярный день; 21.12 — полярная ночь.
    final day = SunTimes.stateAt(DateTime.utc(2026, 6, 21, 10), 69.649, 18.956);
    expect(day.day, isTrue);
    expect(day.polar, isTrue);
    expect(day.next?.kind, SunEventKind.sunset);
    final night = SunTimes.stateAt(DateTime.utc(2026, 12, 21, 10), 69.649, 18.956);
    expect(night.day, isFalse);
    expect(night.polar, isTrue);
    expect(night.next?.kind, SunEventKind.sunrise);
  });
}
