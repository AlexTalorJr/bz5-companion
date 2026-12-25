// v0.2.57+256 — единицы и длительность на языке приложения, дата без
// загруженных месяцев, шаг оси, список «Что нового».
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:bz5_companion/data/chart_axis.dart';
import 'package:bz5_companion/l10n/format.dart';
import 'package:bz5_companion/l10n/release_notes.dart';
import 'package:bz5_companion/l10n/strings.dart';

/// Подписи оси, которую рисует fl_chart: оба конца и деления между ними.
List<String> _labels(double min, double max) {
  final step = niceStep(max - min);
  final ticks = <double>[min];
  for (var n = (min / step).ceil(); n * step < max; n++) {
    if (n * step > min) ticks.add(n * step);
  }
  ticks.add(max);
  return [for (final v in ticks) stepLabel(v, step)].nonNulls.toList();
}

void main() {
  tearDown(() => S.locale = 'en');

  // Первым: пока русские месяцы не загружены.
  test('дата без загруженных месяцев не бросает', () {
    S.locale = 'ru';
    expect(localDate('d MMMM y', DateTime(2026, 12, 25)), '25 December 2026');
  });

  test('после загрузки — по-русски', () async {
    await initializeDateFormatting('ru');
    S.locale = 'ru';
    expect(localDate('d MMMM y', DateTime(2026, 12, 25)), '25 декабря 2026');
    S.locale = 'en';
    expect(localDate('d MMMM y', DateTime(2026, 12, 25)), '25 December 2026');
  });

  test('единицы на языке приложения', () {
    S.locale = 'ru';
    expect([U.km, U.kmh, U.kwh, U.kw, U.mv, U.mohm, U.kwh100],
        ['км', 'км/ч', 'кВт·ч', 'кВт', 'мВ', 'МОм', 'кВт·ч/100 км']);
    S.locale = 'en';
    expect([U.km, U.kmh, U.kwh, U.kw, U.mv, U.mohm, U.kwh100],
        ['km', 'km/h', 'kWh', 'kW', 'mV', 'MΩ', 'kWh/100 km']);
  });

  test('длительность', () {
    S.locale = 'ru';
    expect(durText(const Duration(minutes: 80)), '1 ч 20 мин');
    expect(durText(const Duration(minutes: 60)), '1 ч 0 мин');
    expect(durText(const Duration(minutes: 20, seconds: 5)), '20 мин');
    expect(durText(const Duration(minutes: 20, seconds: 5), seconds: true),
        '20 мин 5 с');
    expect(durText(const Duration(seconds: 45)), '45 с');
    S.locale = 'en';
    expect(durText(const Duration(minutes: 80), seconds: true), '1 h 20 min');
  });

  test('до конца зарядки', () {
    S.locale = 'ru';
    expect(etaText(59), '<1 мин');
    expect(etaText(59, approx: true), '<1 мин');
    expect(etaText(60, approx: true), '~1 мин');
    // 1,995 ч: раньше выходило «1h 60m».
    expect(etaText(1.995 * 3600), '2 ч 0 мин');
  });

  test('шаг оси: круглый, без подписей вплотную', () {
    expect(niceStep(161.1), 50);
    expect(niceStep(1), 0.2);
    expect(niceStep(5), 1);
    expect(niceStep(0), 1);
    expect(niceStep(double.nan), 1);
    // Фото 28.08: узкий диапазон давал повторы.
    for (final (lo, hi) in [
      (0.0, 157.75),
      (3254.6, 3267.4),
      (3291.0, 3497.0),
      (20.9, 24.1),
      (-6.3, 2.4),
      (0.0, 4.3),
    ]) {
      final l = _labels(lo, hi);
      expect(l.toSet().length, l.length, reason: '$lo…$hi: $l');
      expect(l.length, inInclusiveRange(2, 6), reason: '$lo…$hi: $l');
    }
    expect(_labels(-6.3, 2.4), ['-6', '-4', '-2', '0', '2']);
  });

  test('«Что нового»: свежая запись сверху, оба языка полны', () {
    final v = [
      for (final n in kReleaseNotes)
        [for (final p in n.version.split('.')) int.parse(p)]
    ];
    for (var i = 1; i < v.length; i++) {
      expect(v[i - 1][2], greaterThan(v[i][2]));
      expect(kReleaseNotes[i - 1].date.isBefore(kReleaseNotes[i].date), false);
    }
    for (final n in kReleaseNotes) {
      S.locale = 'ru';
      final ru = n.items;
      S.locale = 'en';
      expect(ru.length, n.items.length, reason: n.version);
      expect(ru.every((t) => RegExp('[а-я]').hasMatch(t)), true);
      expect(n.items.any((t) => RegExp('[а-я]').hasMatch(t) && !t.contains('кВт')),
          false);
    }
  });
}
