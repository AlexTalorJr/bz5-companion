// v0.2.34+233 — событийный счёт энергии на настоящем корпусе.
//
// Тот же эталон, что у tools/mirror_plus233_events.py: корпус recon 09.11
// 18:10–19:00 (шесть сигналов счёта, ключи без _priority/_tail) в
// tools/data/recon_corpus_20261109_energy6.csv.gz. Питоновское зеркало
// проверяет правило; этот тест — что Dart считает то же самое, без машины.

@Timeout(Duration(seconds: 60))
library;

import 'dart:convert';
import 'dart:io';

import 'package:bz5_companion/services/energy_split_service.dart';
import 'package:bz5_companion/services/firehose_check.dart';
import 'package:flutter_test/flutter_test.dart';

const int _refStartMs = 1794237000000; // 09.11.2026 18:10 +03:00
const int _refEndMs = 1794240000000; // 19:00

List<({int t, String name, double v})> _loadFixture() {
  final raw = File('tools/data/recon_corpus_20261109_energy6.csv.gz')
      .readAsBytesSync();
  final text = utf8.decode(gzip.decode(raw));
  var t = 0;
  var sig = <String>[];
  final out = <({int t, String name, double v})>[];
  for (final line in const LineSplitter().convert(text)) {
    if (line.isEmpty) continue;
    if (line.startsWith('#t0=')) {
      t = int.parse(line.substring(4));
      continue;
    }
    if (line.startsWith('#signals=')) {
      sig = line.substring('#signals='.length).split(',');
      continue;
    }
    if (line.startsWith('#')) continue;
    final f = line.split(',');
    t += int.parse(f[0]);
    out.add((t: t, name: sig[int.parse(f[1])], v: double.parse(f[2])));
  }
  return out;
}

EventEnergySums _corpusSums() {
  final acc = EventEnergyAccumulator(_refStartMs);
  for (final e in _loadFixture()) {
    if (e.t < _refStartMs || e.t > _refEndMs) continue;
    acc.add(e.name, e.v, e.t);
  }
  return acc.snapshot();
}

void main() {
  test('corpus 09.11: sums match the reference', () {
    final s = _corpusSums();
    expect(s.packKwh, closeTo(3.60, 0.01));
    expect(s.tractionKwh - s.regenKwh, closeTo(2.72, 0.01));
    expect(s.regenKwh, closeTo(1.75, 0.01));
    expect(s.shaftTractionKwh, closeTo(3.96, 0.01));
    expect(s.shaftRegenKwh, closeTo(1.93, 0.01));
    expect(s.coveredSeconds, closeTo(2966, 1));
    expect(s.negativeIntervals, 0);
    expect(s.gaps, 0);
    expect(s.minutes, 49);
    expect(s.minutesLow, 1);
    expect(s.minutesNegative, 0);
    expect(s.minuteMinKw, closeTo(0.15, 0.005));
    // v0.2.36+235: ни одной минуты ниже −0.3, серий нет.
    expect(s.minutesBelowRun, 0);
    expect(s.negRunMax, 0);
    // v0.2.35+234: рекуперация в батарею — меньше инверторной, у счётчика
    // 0x2D0 за ту поездку +1.6 (Друг 3: ∫V·I(−) 1.57).
    expect(s.batteryRegenKwh, closeTo(1.583, 0.005));
  });

  test('corpus 09.11: split 2.72 / 0.87, checks pass, parts sum to pack', () {
    final s = _corpusSums();
    final r = computeEnergySplitEvents(
        s,
        DateTime.fromMillisecondsSinceEpoch(_refStartMs),
        DateTime.fromMillisecondsSinceEpoch(_refEndMs));
    expect(r.model, EnergySplitModel.versionV2);
    expect(r.rejected, isNull);
    expect(r.motionKwh, closeTo(2.72, 0.01));
    expect(r.climateKwh, closeTo(0.87, 0.01));
    expect(r.otherKwh, 0.0);
    expect(r.motionKwh! + r.climateKwh!, closeTo(r.packKwh, 1e-9));
  });

  test('sums survive trips.extra and keep the other keys', () {
    final s = _corpusSums();
    final patch = jsonDecode(s.toExtraPatch()) as Map<String, dynamic>;
    final merged = <String, dynamic>{
      'v': 1,
      'speedHist': [1, 2, 3],
      'source': 'hal',
      ...patch,
    };
    expect(merged['speedHist'], [1, 2, 3]);
    expect(merged['source'], 'hal');
    final back = EventEnergySums.fromExtra(jsonEncode(merged))!;
    expect(back.packKwh, closeTo(s.packKwh, 1e-4));
    expect(back.regenKwh, closeTo(s.regenKwh, 1e-4));
    expect(back.counts, s.counts);
    expect(back.minutes, s.minutes);
    expect(back.batteryRegenKwh, closeTo(s.batteryRegenKwh!, 1e-4));
    expect(back.negRunMax, s.negRunMax);
    expect(back.minutesBelowRun, s.minutesBelowRun);
    expect(EventEnergySums.fromExtra('{"v":1,"speedHist":[1]}'), isNull);
    expect(EventEnergySums.fromExtra('not json'), isNull);
  });

  test('gap over 5 s and a negative interval are not integrated', () {
    final acc = EventEnergyAccumulator(0);
    acc.add('pack_voltage', 400, 0);
    acc.add('pack_current', 10, 0);
    acc.add('inverter_current', 0, 0);
    acc.add('pack_current', 10, 2000);
    acc.add('pack_current', 10, 1500); // назад: не считается, часы стоят
    acc.add('pack_current', 10, 3000);
    acc.add('pack_current', 10, 9000); // разрыв 6 с
    acc.add('pack_current', 10, 10000);
    final s = acc.snapshot();
    expect(s.negativeIntervals, 1);
    expect(s.gaps, 1);
    expect(s.coveredSeconds, closeTo(4.0, 1e-9));
    expect(s.packKwh, closeTo(4.0 * 4 / 3600, 1e-12));
  });

  test('checks: regen above shaft and bad board minutes leave no parts', () {
    EventEnergySums sums(
            {double regen = 1.0,
            int low = 0,
            int neg = 0,
            int neg3 = 0,
            int? run = 0}) =>
        EventEnergySums(
          packKwh: 3.0,
          tractionKwh: 3.0,
          regenKwh: regen,
          shaftTractionKwh: 3.0,
          shaftRegenKwh: 1.2,
          coveredSeconds: 1000,
          negativeIntervals: 0,
          gaps: 0,
          counts: const [0, 0, 0, 0, 0, 0],
          minutes: 16,
          minutesLow: low,
          minutesNegative: neg,
          minuteMinKw: 0.5,
          minutesBelowRun: neg3,
          negRunMax: run,
        );
    final a = DateTime.fromMillisecondsSinceEpoch(0);
    final b = DateTime.fromMillisecondsSinceEpoch(1000000);
    expect(computeEnergySplitEvents(sums(), a, b).motionKwh,
        closeTo(2.0, 1e-12));
    final r1 = computeEnergySplitEvents(sums(regen: 1.4), a, b);
    expect(r1.rejected, 'regen_above_shaft');
    expect(r1.hasSplit, isFalse);
    expect(r1.packKwh, 3.0);
    expect(computeEnergySplitEvents(sums(low: 2), a, b).rejected,
        'board_minutes');
    expect(
        computeEnergySplitEvents(sums(neg: 1, neg3: 1, run: 1), a, b)
            .rejected,
        'board_minutes');
    // v0.2.36+235: одна минута между −0.5 и −0.3 кВт проходит, две подряд
    // ниже −0.3 — нет, две порознь — проходят.
    expect(computeEnergySplitEvents(sums(neg3: 1, run: 1), a, b).rejected,
        isNull);
    expect(computeEnergySplitEvents(sums(neg3: 2, run: 2), a, b).rejected,
        'board_minutes');
    expect(computeEnergySplitEvents(sums(neg3: 2, run: 1), a, b).rejected,
        isNull);
    // Суммы до +235 (серии не считались): прежнее правило.
    expect(computeEnergySplitEvents(sums(neg3: 1, run: null), a, b).rejected,
        'board_minutes');
    // v0.2.42+241 (вариант А): покрытие 0.77 — части по покрытой части,
    // их сумма равна паку сумм, покрытие пишется как есть.
    final part = computeEnergySplitEvents(
        sums(), a, DateTime.fromMillisecondsSinceEpoch(1300000));
    expect(part.hasSplit, isTrue);
    expect(part.coverage, closeTo(1000 / 1300, 1e-9));
    expect(part.motionKwh! + part.climateKwh! + part.otherKwh!,
        closeTo(3.0, 1e-12));
    expect(EnergySplitModel.twoParts(EnergySplitModel.versionV2s), isTrue);
    expect(EnergySplitModel.twoParts(EnergySplitModel.version), isFalse);
  });

  test('board minutes +235: runs below -0.3 kW counted on neighbouring minutes',
      () {
    // Бортовая сеть минуты = (E_пак − E_инв) / покрытое время; инвертор 0,
    // мощность минуты задаёт ток батареи при 400 В.
    EventEnergySums minutes(List<double> kws) {
      final acc = EventEnergyAccumulator(0);
      var t = 0;
      for (final kw in kws) {
        for (var k = 0; k < 60000; k += 1000) {
          acc.add('pack_voltage', 400, t + k);
          acc.add('inverter_current', 0, t + k);
          acc.add('pack_current', kw * 1000 / 400, t + k);
        }
        t += 60000;
      }
      acc.add('pack_current', 0, t);
      return acc.snapshot();
    }

    final apart = minutes([1.0, -0.4, 1.0, -0.4, 1.0]);
    expect(apart.minutesBelowRun, 2);
    expect(apart.negRunMax, 1);
    expect(apart.minutesNegative, 0);
    final together = minutes([1.0, -0.4, -0.4, 1.0]);
    expect(together.negRunMax, 2);
    final last = minutes([1.0, -0.6]);
    expect(last.minutesNegative, 1);
    expect(last.negRunMax, 1);
    // Суммы до +235 в extra: `neg` — минуты ниже −0.3, серии нет.
    final old = EventEnergySums.fromExtra(
        '{"v":1,"evE":{"f":1,"pack":1,"trac":1,"regen":0,"shTrac":1,'
        '"shRegen":0,"covS":600,"neg":0,"gaps":0,"n":{},'
        '"min":{"n":10,"low":0,"neg":1}}}')!;
    expect(old.negRunMax, isNull);
    expect(old.minutesBelowRun, 1);
    expect(energySplitCheck(old), 'board_minutes');
  });

  test('+238: two-minute windows decide, a noise minute does not reject', () {
    EventEnergySums minutes(List<double> kws) {
      final acc = EventEnergyAccumulator(0);
      var t = 0;
      for (final kw in kws) {
        for (var k = 0; k < 60000; k += 1000) {
          acc.add('pack_voltage', 400, t + k);
          acc.add('inverter_current', 0, t + k);
          acc.add('pack_current', kw * 1000 / 400, t + k);
        }
        t += 60000;
      }
      acc.add('pack_current', 0, t);
      return acc.snapshot();
    }

    // Как поездка 521: одна минута −1.29 кВт между минутами по 1 кВт.
    // +239: 11 минут — доля минут ниже 0.2 кВт (1 из 11) в пределе 10 %,
    // решают окна. На 4 минутах (+238) бракувала доля, и тест падал в CI.
    final noisy = minutes(
        [1.0, 1.0, 1.0, 1.0, 1.0, -1.29, 1.0, 1.0, 1.0, 1.0, 1.0]);
    expect(noisy.minutes, 11);
    expect(noisy.minutesLow, 1);
    expect(noisy.windowsBelowRun, 0);
    expect(noisy.windowMinKw, closeTo(-0.145, 1e-9));
    expect(noisy.noiseMinutes, [5]);
    expect(noisy.minutesNegative, 1);
    expect(energySplitCheck(noisy), isNull);
    final pair = minutes([1.0, -0.2, -0.5, 1.0]);
    expect(pair.windowsBelowRun, 1);
    expect(pair.windowMinKw, closeTo(-0.35, 1e-9));
    // v0.2.42+241: у окна своя причина.
    expect(energySplitCheck(pair), 'board_window');
    final apart = minutes([1.0, -0.4, 1.0, -0.4]);
    expect(apart.windowsBelowRun, 0);
    expect(apart.perMinute.length, 4);
    expect(apart.perMinute[1].$1, 1);
    expect(apart.perMinute[1].$2, closeTo(-0.4, 1e-9));
    // Значения по минутам, окна и шум переживают extra.
    final back = EventEnergySums.fromExtra(noisy.toExtraPatch())!;
    expect(back.windowsBelowRun, 0);
    expect(back.noiseMinutes, [5]);
    expect(back.perMinute.length, 11);
    expect(back.perMinute[5].$2, closeTo(-1.29, 1e-9));
    expect(back.perMinute[5].$3, 60);
    // Суммы +235…+237 (ключа w2 нет): правило серий, шум бракует.
    final mid = EventEnergySums.fromExtra(
        '{"v":1,"evE":{"f":1,"pack":1,"trac":1,"regen":0,"shTrac":1,'
        '"shRegen":0,"covS":600,"neg":0,"gaps":0,"n":{},'
        '"min":{"n":10,"low":0,"neg":1,"neg3":1,"run":1}}}')!;
    expect(mid.windowsBelowRun, isNull);
    expect(energySplitCheck(mid), 'board_minutes');
  });

  test('+241: Friend 3 rules on sums with windows; variant A coverage', () {
    // Бортовая сеть минуты задаётся током батареи при 400 В, инвертор 0.
    EventEnergySums minutes(List<double> kws) {
      final acc = EventEnergyAccumulator(0);
      var t = 0;
      for (final kw in kws) {
        for (var k = 0; k < 60000; k += 1000) {
          acc.add('pack_voltage', 400, t + k);
          acc.add('inverter_current', 0, t + k);
          acc.add('pack_current', kw * 1000 / 400, t + k);
        }
        t += 60000;
      }
      acc.add('pack_current', 0, t);
      return acc.snapshot();
    }

    // Три минуты ниже нуля из семи — больше 10 %: брак.
    final three = minutes([1.0, -0.1, 1.0, -0.1, 1.0, -0.1, 1.0]);
    expect(three.minutesBelowZero, 3);
    expect(three.windowsBelowRun, 0);
    expect(energySplitCheck(three), 'board_negative_minutes');
    // Две минуты ниже нуля — проходят; доля минут ниже 0.2 кВт больше не
    // решает (раньше 2 из 7 браковали).
    final two = minutes([1.0, -0.1, 1.0, -0.1, 1.0, 1.0, 1.0]);
    expect(two.minutesLow, 2);
    expect(energySplitCheck(two), isNull);
    // Итог бортовой сети за поездку меньше нуля — брак.
    final neg = minutes([-0.2, -0.2, -0.2]);
    expect(energySplitCheck(neg), 'board_total');
    // Счётчик переживает extra; у сумм +238…+240 (нет `neg0`) — по `pm`.
    expect(EventEnergySums.fromExtra(three.toExtraPatch())!.minutesBelowZero,
        3);
    final mid = EventEnergySums.fromExtra(
        '{"v":1,"evE":{"f":1,"pack":1,"trac":1,"regen":0,"shTrac":1,'
        '"shRegen":0,"covS":600,"neg":0,"gaps":0,"n":{},'
        '"min":{"n":4,"low":1,"neg":0,"neg3":0,"run":0,"w2":0,'
        '"pm":[[0,1.0,60],[1,-0.2,60],[2,-0.1,60],[3,0.5,60]]}}}')!;
    expect(mid.minutesBelowZero, 2);
    // Суммы до +238: счётчика нет.
    expect(
        EventEnergySums.fromExtra(
                '{"v":1,"evE":{"f":1,"pack":1,"trac":1,"regen":0,"shTrac":1,'
                '"shRegen":0,"covS":600,"neg":0,"gaps":0,"n":{},'
                '"min":{"n":10,"low":0,"neg":0,"neg3":0,"run":0}}}')!
            .minutesBelowZero,
        isNull);
    // Меньше 3 минут покрытых сумм — частей нет, оценки по hal_samples нет.
    final short = minutes([1.0, 1.0]);
    final r = computeTripEnergySplit(short, const [],
        DateTime.fromMillisecondsSinceEpoch(0),
        DateTime.fromMillisecondsSinceEpoch(600000));
    expect(r.hasSplit, isFalse);
    expect(r.model, EnergySplitModel.versionV2);
  });

  test('+238: raw event ring keeps 90 s of currents and voltage', () {
    final ring = EnergyEventRing();
    for (var t = 0; t <= 200000; t += 1000) {
      ring.add(t, 'pack_current', 1);
      ring.add(t, 'motor_rpm', 1);
    }
    expect(ring.length, 91);
    final csv = ring.toCsv('# head');
    expect(csv.startsWith('# head\nts_ms,name,value\n110000,pack_current,1.0'),
        isTrue);
    ring.clear();
    expect(ring.length, 0);
  });

  test('+239: 12 V held by the frame period — BZ3 every 30 s, BZ5 1 Hz',
      () {
    EventEnergySums run(int periodMs, int stopAtMs) {
      final acc = EventEnergyAccumulator(0);
      acc.add('pack_voltage_fine', 400, 0);
      acc.add('inverter_current', 8, 0);
      acc.add('pack_current', 10, 0);
      for (var t = 1000; t <= 600000; t += 1000) {
        if (t <= stopAtMs && t % periodMs == 0) acc.addBoard12(30);
        acc.add('pack_current', 10, t);
      }
      return acc.snapshot();
    }

    // BZ3: кадр раз в 30 с. Первый период держится 10 с, дальше 45 с.
    final bz3 = run(30000, 600000);
    // Кадр приходит с меткой прошлого события HAL (на 1 с раньше): до
    // первого кадра 29 с без тока, после него 10 с, затем 19 с пропуска.
    expect(bz3.board12CoveredSeconds, closeTo(552, 1e-6));
    expect(bz3.board12CoveredSeconds / bz3.coveredSeconds,
        greaterThan(EnergySplitModel.minCoverage));
    // BZ5: 1 Гц, кадры кончились на 100 с — держится 10 с, как в +237.
    final bz5 = run(1000, 100000);
    expect(bz5.board12CoveredSeconds, closeTo(110, 1e-6));
    // Пропуск 40 с на BZ5 не растягивает удержание: период — меньший из
    // двух последних.
    final h = Board12Hold()
      ..frame(0)
      ..frame(1000)
      ..frame(41000);
    expect(h.holdMs, Board12Hold.minMs);
    final slow = Board12Hold()
      ..frame(0)
      ..frame(30000)
      ..frame(60000);
    expect(slow.holdMs, 45000);
    expect(slow.fresh(105000), isTrue);
    expect(slow.fresh(105001), isFalse);
    slow.reset();
    expect(slow.fresh(60000), isFalse);
  });

  test('firehose counters: first and last per trip, status kept', () {
    final acc = EventEnergyAccumulator(0);
    acc.firehoseStatus = FirehoseCheck.ok;
    acc.addFirehose('gb_cycle_discharge_kwh', 0.0);
    acc.addFirehose('gb_cycle_discharge_kwh', 1.7);
    acc.addFirehose('gb_cycle_regen_kwh', 0.4);
    acc.addFirehose('fh_energy_state', 2); // контрольное поле не копится
    final s = acc.snapshot();
    expect(s.firehose['gb_cycle_discharge_kwh'], (0.0, 1.7));
    expect(s.firehose.containsKey('fh_energy_state'), isFalse);
    final back = EventEnergySums.fromExtra(s.toExtraPatch())!;
    expect(back.firehoseStatus, FirehoseCheck.ok);
    expect(back.firehose['gb_cycle_regen_kwh'], (0.4, 0.4));
  });

  test('firehose check: match -> ok, divergence held 10 s -> mismatch until the next trip', () {
    final c = FirehoseCheck();
    expect(c.feed('ac_temp_main', 22.5, 0), isFalse);
    expect(c.feed('fh_ac_temp_main_c', 22.5, 500), isTrue);
    expect(c.state, FirehoseCheck.ok);
    // Короткое расхождение на смене уставки — норма.
    c.feed('ac_temp_main', 23.0, 1000);
    expect(c.state, FirehoseCheck.ok);
    c.feed('fh_ac_temp_main_c', 23.0, 1800);
    expect(c.state, FirehoseCheck.ok);
    // Расхождение дольше 10 с — mismatch, и обратно не возвращается.
    c.feed('fh_energy_state', 2, 2000);
    c.feed('energy_state', 5, 2100);
    expect(c.feed('fh_energy_state', 2, 13000), isTrue);
    expect(c.state, FirehoseCheck.mismatch);
    c.feed('fh_energy_state', 5, 14000);
    expect(c.state, FirehoseCheck.mismatch);
    // Новая поездка — проверка заново, совпадение снова даёт ok.
    c.resetForTrip();
    expect(c.state, FirehoseCheck.unchecked);
    expect(c.feed('energy_state', 5, 20000), isTrue);
    expect(c.state, FirehoseCheck.ok);
  });

  test('v2s estimate goes through the same checks: regen above shaft -> no parts', () {
    // 10 минут по 3 с: пак 10 кВт, инвертор то тяга, то рекуперация 40 кВт,
    // вал рекуперации нет (момент всегда > 0) — рекуперация инвертора
    // больше вала, как у поездки 1223 (12.11).
    final start = DateTime.fromMillisecondsSinceEpoch(0);
    final pts = <({DateTime ts, String name, double v})>[];
    for (var t = 0; t <= 600; t += 3) {
      final ts = DateTime.fromMillisecondsSinceEpoch(t * 1000);
      pts.add((ts: ts, name: 'pack_voltage', v: 400));
      pts.add((ts: ts, name: 'pack_current', v: 25));
      pts.add((ts: ts, name: 'inverter_current', v: (t ~/ 3).isEven ? 60 : -100));
      pts.add((ts: ts, name: 'motor_torque', v: 50));
      pts.add((ts: ts, name: 'motor_rpm', v: 3000));
    }
    final end = DateTime.fromMillisecondsSinceEpoch(600 * 1000);
    final raw = computeEnergySplitV2(pts, start, end);
    expect(raw.hasSplit, isTrue);
    final r = computeEnergySplitAuto(pts, start, end);
    expect(r.model, EnergySplitModel.versionV2s);
    expect(r.rejected, 'regen_above_shaft');
    expect(r.hasSplit, isFalse);
    expect(r.packKwh, raw.packKwh);
  });

  // ── v0.2.38+237: бортовая сеть 12 В — «Прочее» ──
  //
  // 400 В, батарея 10 А, инвертор 8 А, нагрузка 12 В 30 А, 600 с — тот же
  // случай, что в tools/mirror_plus233_events.py (_selftest_board12).
  EventEnergySums board12Sums(int boardUntilMs) {
    final acc = EventEnergyAccumulator(0);
    acc.add('pack_voltage_fine', 400, 0);
    acc.add('inverter_current', 8, 0);
    acc.add('pack_current', 10, 0);
    for (var t = 1000; t <= 600000; t += 1000) {
      if (t <= boardUntilMs) acc.addBoard12(30);
      acc.add('pack_current', 10, t);
    }
    return acc.snapshot();
  }

  final t0 = DateTime.fromMillisecondsSinceEpoch(0);
  final t600 = DateTime.fromMillisecondsSinceEpoch(600000);

  test('+237: 12 V board net becomes "other", the sum stays the pack', () {
    final s = board12Sums(600000);
    final expB = EnergySplitModel.board12Kw(30) * 600 / 3600.0;
    expect(s.board12Kwh, closeTo(expB, 1e-6));
    expect(s.board12CoveredSeconds, closeTo(600, 1e-6));
    final r = computeEnergySplitEvents(s, t0, t600);
    expect(r.otherKwh, closeTo(expB, 1e-6));
    expect(r.climateKwh, closeTo(0.8 * 600 / 3600.0 - expB, 1e-6));
    expect(r.motionKwh! + r.climateKwh! + r.otherKwh!,
        closeTo(s.packKwh, 1e-9));
    expect(r.model, EnergySplitModel.versionV2);
  });

  test('+237: a stale 12 V current is not held; low coverage gives no '
      '"other"', () {
    final s = board12Sums(100000);
    expect(s.board12CoveredSeconds, closeTo(110, 1e-6));
    final r = computeEnergySplitEvents(s, t0, t600);
    expect(r.otherKwh, 0);
    expect(r.climateKwh, closeTo(0.8 * 600 / 3600.0, 1e-6));
  });

  test('+237: sums survive trips.extra with the 12 V keys', () {
    final s = board12Sums(600000);
    final back = EventEnergySums.fromExtra(s.toExtraPatch())!;
    expect(back.board12Kwh, closeTo(s.board12Kwh!, 1e-4));
    expect(back.board12CoveredSeconds, closeTo(600, 1e-3));
    // Суммы до +237: ключей нет — тока 12 В не было.
    expect(_corpusSums().board12Kwh, isNull);
  });

  test('+237: which rows and labels the card shows', () {
    expect(EnergySplitModel.showsOther('v1', 0), isTrue);
    expect(EnergySplitModel.showsOther('v2', 0), isFalse);
    expect(EnergySplitModel.showsOther('v2', 0.1), isTrue);
    expect(EnergySplitModel.climateLabelKey('v1', 0.2), 'trip.split_climate');
    expect(EnergySplitModel.climateLabelKey('v2', 0),
        'trip.split_climate_board');
    expect(EnergySplitModel.climateLabelKey('v2', 0.1),
        'trip.split_climate_hv');
    expect(EnergySplitModel.otherIsEstimate('v2', 0.1), isTrue);
    expect(EnergySplitModel.otherIsEstimate('v1', 0.1), isFalse);
  });
}
