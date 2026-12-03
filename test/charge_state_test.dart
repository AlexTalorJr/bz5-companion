// v0.2.37+236 — этап зарядки по DEVICE_STATE, «залито» по счётчику 0x2D0,
// сверка наружной температуры. Чистая логика из
// lib/services/charge_state.dart; те же случаи держит зеркало
// tools/mirror_plus236_charge.py.

import 'package:flutter_test/flutter_test.dart';

import 'package:bz5_companion/services/charge_state.dart';

void main() {
  group('chargeStageOf', () {
    test('таблица Друга 3 (21.11) при вставленном пистолете', () {
      expect(chargeStageOf(deviceState: 1, gun: 2), ChargeStage.charging);
      expect(chargeStageOf(deviceState: 0, gun: 3), ChargeStage.handshake);
      expect(chargeStageOf(deviceState: 2, gun: 2), ChargeStage.finished);
      // 15 до зарядки — подключено, не идёт; 15 после зарядки — закончена.
      expect(chargeStageOf(deviceState: 15, gun: 2), ChargeStage.plugged);
      expect(chargeStageOf(deviceState: 15, gun: 3), ChargeStage.plugged);
      expect(
          chargeStageOf(deviceState: 15, gun: 2, chargedThisPlugIn: true),
          ChargeStage.finished);
    });

    test('пистолет «нет» закрывает сессию при любом состоянии', () {
      expect(chargeStageOf(deviceState: 1, gun: 1), ChargeStage.none);
      expect(chargeStageOf(deviceState: 2, gun: 1), ChargeStage.none);
      expect(
          chargeStageOf(deviceState: 15, gun: 1, chargedThisPlugIn: true),
          ChargeStage.none);
    });

    test('состояние не известно — null, решает запасной путь', () {
      expect(chargeStageOf(deviceState: null, gun: 2), isNull);
      expect(chargeStageOf(deviceState: 7, gun: 2), isNull);
    });

    test('пистолет не известен — этап по состоянию', () {
      expect(chargeStageOf(deviceState: 1), ChargeStage.charging);
      // По 15 без пистолета сказать «подключено» нечем.
      expect(chargeStageOf(deviceState: 15), ChargeStage.none);
      expect(chargeStageOf(deviceState: 15, chargedThisPlugIn: true),
          ChargeStage.none);
    });

    test('DC 20.11 целиком: вставка, 135 с при 15, согласование, зарядка, '
        'остановка станцией, кабель в порту, вынимание', () {
      var charged = false;
      ChargeStage? step(double ds, double gun) {
        charged = nextChargedThisPlugIn(charged, deviceState: ds, gun: gun);
        return chargeStageOf(
            deviceState: ds, gun: gun, chargedThisPlugIn: charged);
      }

      expect(step(15, 1), ChargeStage.none);
      expect(step(15, 3), ChargeStage.plugged); // 135 с согласования
      expect(step(0, 3), ChargeStage.handshake);
      expect(step(1, 3), ChargeStage.charging);
      expect(step(2, 3), ChargeStage.finished); // секунды
      expect(step(15, 3), ChargeStage.finished); // кабель в порту
      expect(step(15, 1), ChargeStage.none);
      // Следующая вставка начинается заново.
      expect(step(15, 2), ChargeStage.plugged);
    });

    test('nextChargedThisPlugIn: ставят 1 и 2, снимает только «нет '
        'пистолета»', () {
      expect(nextChargedThisPlugIn(false, deviceState: 15, gun: 2), isFalse);
      expect(nextChargedThisPlugIn(false, deviceState: 0, gun: 2), isFalse);
      expect(nextChargedThisPlugIn(false, deviceState: 1, gun: 2), isTrue);
      expect(nextChargedThisPlugIn(false, deviceState: 2, gun: 2), isTrue);
      expect(nextChargedThisPlugIn(true, deviceState: 15, gun: 2), isTrue);
      expect(nextChargedThisPlugIn(true, deviceState: 15), isTrue);
      expect(nextChargedThisPlugIn(true, deviceState: 15, gun: 1), isFalse);
      expect(nextChargedThisPlugIn(true, deviceState: 1, gun: 1), isFalse);
    });

    test('+240: рост остатка после сна — «закончена», пока пистолет '
        'вставлен', () {
      // Утро 25.11: остаток 24.4 → 65.2, DEVICE_STATE 15, AC вставлен.
      var charged = nextChargedThisPlugIn(false,
          deviceState: 15, gun: 2, storedRise: true);
      expect(charged, isTrue);
      expect(
          chargeStageOf(deviceState: 15, gun: 2, chargedThisPlugIn: charged),
          ChargeStage.finished);
      // Следующие кадры без роста признак держат.
      charged = nextChargedThisPlugIn(charged, deviceState: 15, gun: 2);
      expect(charged, isTrue);
      // Пистолет вынули — снято; вставили снова — «подключено».
      charged = nextChargedThisPlugIn(charged, deviceState: 15, gun: 1);
      expect(charged, isFalse);
      charged = nextChargedThisPlugIn(charged, deviceState: 15, gun: 2);
      expect(
          chargeStageOf(deviceState: 15, gun: 2, chargedThisPlugIn: charged),
          ChargeStage.plugged);
      // Рост при вынутом пистолете признак не ставит.
      expect(
          nextChargedThisPlugIn(false,
              deviceState: 15, gun: 1, storedRise: true),
          isFalse);
    });
  });

  group('chargeTypeOf', () {
    test('пистолет первым, тип зарядки вторым', () {
      expect(chargeTypeOf(gun: 2), 'AC');
      expect(chargeTypeOf(gun: 3), 'DC');
      expect(chargeTypeOf(gun: 1, fhType: 8), isNull);
      expect(chargeTypeOf(fhType: 9), 'AC');
      expect(chargeTypeOf(fhType: 11), 'DC');
      expect(chargeTypeOf(gun: 3, fhType: 9), 'DC');
    });
  });

  group('ChargedEnergyCounter', () {
    test('DC 20.11: 1.3 до вставки, 14.0 в конце — +12.7', () {
      final c = ChargedEnergyCounter();
      c.feed(1.3);
      c.feed(1.3);
      c.open(beforeCharging: true);
      expect(c.kwh, 0);
      expect(c.fromStart, isTrue);
      for (final v in [1.3, 1.7, 2.1, 6.5, 12.9, 14.0, 14.0]) {
        c.feed(v);
      }
      expect(c.kwh, closeTo(12.7, 1e-9));
      c.close();
      expect(c.kwh, isNull);
    });

    test('вне сессии счётчик не копится: рекуперация до вставки не в счёт',
        () {
      final c = ChargedEnergyCounter();
      c.feed(0.2);
      c.feed(1.3);
      c.open(beforeCharging: true);
      c.feed(1.8);
      expect(c.kwh, closeTo(0.5, 1e-9));
    });

    test('сброс подтверждается вторым кадром, счёт идёт от кандидата', () {
      final c = ChargedEnergyCounter();
      c.feed(5.0);
      c.feed(5.0);
      c.open(beforeCharging: true);
      c.feed(6.0);
      c.feed(0.4);
      c.feed(1.0);
      expect(c.resets, 1);
      expect(c.kwh, closeTo(1.6, 1e-9));
    });

    test('+237: ложный одиночный ноль (13.11 17:44) — не сброс и не '
        'прирост', () {
      final c = ChargedEnergyCounter();
      c.feed(5.9);
      c.feed(5.9);
      c.open(beforeCharging: true);
      c.feed(0.0);
      c.feed(5.9);
      expect(c.resets, 0);
      expect(c.kwh, closeTo(0.0, 1e-9));
      c.feed(6.1);
      expect(c.kwh, closeTo(0.2, 1e-9));
    });

    test('+237: пробуждение посреди зарядки, первый кадр — ложный ноль', () {
      final c = ChargedEnergyCounter();
      c.open(beforeCharging: false);
      c.feed(0.0);
      expect(c.kwh, isNull);
      c.feed(5.9);
      expect(c.kwh, isNull);
      c.feed(6.0);
      expect(c.kwh, closeTo(0.1, 1e-9));
    });

    test('сессия подхвачена на ходу: база — подтверждённый кадр, '
        'fromStart=false', () {
      final c = ChargedEnergyCounter();
      c.open(beforeCharging: false);
      expect(c.kwh, isNull);
      expect(c.fromStart, isFalse);
      c.feed(8.0);
      expect(c.kwh, isNull);
      c.feed(8.4);
      expect(c.kwh, closeTo(0.4, 1e-9));
    });

    test('базы нет, но зарядка ещё не началась — считается с начала', () {
      final c = ChargedEnergyCounter();
      c.open(beforeCharging: true);
      expect(c.fromStart, isTrue);
    });

    test('forget: значение остановленного потока базой не служит', () {
      final c = ChargedEnergyCounter();
      c.feed(3.0);
      c.feed(3.0);
      c.forget();
      c.open(beforeCharging: false);
      expect(c.kwh, isNull);
    });

    test('контроль ∫V·I: только внутрь батареи, разрыв длиннее 120 с не '
        'интегрируется', () {
      final c = ChargedEnergyCounter();
      c.feed(1.0);
      c.open(beforeCharging: true);
      c.addIntegral(-48.0, 60); // 0.8 кВт·ч
      c.addIntegral(2.0, 60); // разряд — не в счёт
      c.addIntegral(-48.0, 300); // разрыв
      c.addIntegral(null, 10);
      expect(c.integralKwh, closeTo(0.8, 1e-9));
    });

    test('расхождение счётчика и интеграла: больше 0.5 кВт·ч и 15 %', () {
      final c = ChargedEnergyCounter();
      c.feed(0.0);
      c.feed(0.0);
      c.open(beforeCharging: true);
      c.feed(10.0);
      for (var i = 0; i < 10; i++) {
        c.addIntegral(-36.0, 100); // по 1.0 кВт·ч
      }
      expect(c.diverged, isFalse);
      c.feed(13.0);
      expect(c.diverged, isTrue);
    });
  });

  group('OutsideTempCheck', () {
    test('firehose показал то же в пределах 10 с — достоверно', () {
      final k = OutsideTempCheck();
      k.feedHal(0, 1000);
      expect(k.feedFirehose(1, 1500), isFalse); // отстал на отсчёт
      expect(k.feedFirehose(0, 2500), isFalse);
      expect(k.untrusted, isFalse);
      // Сверка закрыта: дальнейшие значения не сравниваются.
      expect(k.feedFirehose(5, 60000), isFalse);
      expect(k.untrusted, isFalse);
    });

    test('расхождение держится 10 с — недостоверно до новой поездки', () {
      final k = OutsideTempCheck();
      k.feedHal(4, 1000);
      expect(k.feedFirehose(14, 5000), isFalse);
      expect(k.feedFirehose(14, 11000), isTrue);
      expect(k.untrusted, isTrue);
      expect(k.feedFirehose(14, 12000), isFalse); // флаг уже стоит
      k.resetForTrip();
      expect(k.untrusted, isFalse);
    });

    test('без события HAL сверки нет', () {
      final k = OutsideTempCheck();
      expect(k.feedFirehose(7, 1000), isFalse);
      expect(k.untrusted, isFalse);
    });

    test('серия событий HAL (выезд из гаража): срок считается от '
        'последнего', () {
      final k = OutsideTempCheck();
      k.feedHal(13, 0);
      k.feedFirehose(14, 500);
      k.feedHal(12, 8000);
      expect(k.feedFirehose(13, 10500), isFalse);
      expect(k.feedFirehose(12, 11500), isFalse);
      expect(k.untrusted, isFalse);
    });
  });

  group('StoredEnergyTracker (+238)', () {
    test('ночь 24–25.11: 24.4 → 65.2 после пробуждения — запасено 40.8', () {
      final t = StoredEnergyTracker();
      expect(t.feed(65.2, afterBreak: true), isNull); // до load не принимает
      t.load(lastKwh: 24.4);
      expect(t.feed(65.2, afterBreak: true), isNull);
      expect(t.feed(65.2, afterBreak: false), closeTo(40.8, 1e-9));
      expect(t.storedKwh, closeTo(40.8, 1e-9));
      t.clear();
      expect(t.storedKwh, isNull);
    });

    test('DC 20.11 при работающей голове не запас (вариант А)', () {
      final t = StoredEnergyTracker()..load(lastKwh: 23.7);
      var v = 23.7;
      while (v < 30.75) {
        v = ((v + 0.1) * 10).roundToDouble() / 10;
        t.feed(v, afterBreak: false);
      }
      expect(t.storedKwh, isNull);
      expect(t.lastKwh, 30.8);
      t.feed(31.2, afterBreak: false);
      t.feed(31.2, afterBreak: false);
      expect(t.storedKwh, isNull);
      expect(t.lastKwh, 31.2);
    });

    test('ложный ноль и одиночный выброс после пробуждения', () {
      final t = StoredEnergyTracker()..load(lastKwh: 40.8);
      t.feed(0, afterBreak: true);
      t.feed(40.8, afterBreak: false);
      t.feed(52, afterBreak: true);
      t.feed(40.8, afterBreak: false);
      expect(t.storedKwh, isNull);
      expect(t.lastKwh, 40.8);
    });

    test('два пробуждения на одной стоянке складываются; сумма из настроек',
        () {
      final t = StoredEnergyTracker()..load(lastKwh: 30);
      t.feed(40, afterBreak: true);
      t.feed(40, afterBreak: false);
      t.feed(45, afterBreak: true);
      t.feed(45, afterBreak: false);
      expect(t.storedKwh, closeTo(15, 1e-9));
      final r = StoredEnergyTracker()
        ..load(lastKwh: t.lastKwh, storedKwh: t.storedKwh);
      expect(r.storedKwh, closeTo(15, 1e-9));
      final fresh = StoredEnergyTracker()..load();
      fresh.feed(50, afterBreak: true);
      expect(fresh.storedKwh, isNull);
      expect(fresh.lastKwh, 50);
    });
  });

  group('+243: байт 0 = 4 и «машина потребляет»', () {
    test('+243: DEVICE_STATE 15, пистолет AC и байт 0 = 4 — «закончена»', () {
      // Утро после зарядки во сне: голова проснулась, роста остатка не
      // видно (нет прежнего значения), байт 0 = 4 при вставленном AC.
      final charged =
          nextChargedThisPlugIn(false, deviceState: 15, gun: 2, ctrlByte0: 4);
      expect(charged, isTrue);
      expect(
          chargeStageOf(deviceState: 15, gun: 2, chargedThisPlugIn: charged),
          ChargeStage.finished);
      // Покой без зарядки (6) и зарядка (5) признака не ставят.
      expect(nextChargedThisPlugIn(false, deviceState: 15, gun: 2, ctrlByte0: 6),
          isFalse);
      expect(nextChargedThisPlugIn(false, deviceState: 15, gun: 2, ctrlByte0: 5),
          isFalse);
      // Только AC: DC-пистолет (3) и пистолет не известен — нет.
      expect(nextChargedThisPlugIn(false, deviceState: 15, gun: 3, ctrlByte0: 4),
          isFalse);
      expect(nextChargedThisPlugIn(false, deviceState: 15, ctrlByte0: 4),
          isFalse);
      // Байт не известен — прежнее поведение.
      expect(nextChargedThisPlugIn(false, deviceState: 15, gun: 2), isFalse);
    });

    test('+243: 28.11 — байт 0 = 4 после вынимания не ставит «закончена»',
        () {
      // 15:09:40 пистолет 0 (HAL 1), 15:10:15 байт 0 = 4.
      var charged = true;
      charged = nextChargedThisPlugIn(charged, deviceState: 15, gun: 1);
      expect(charged, isFalse);
      charged =
          nextChargedThisPlugIn(charged, deviceState: 15, gun: 1, ctrlByte0: 4);
      expect(charged, isFalse);
      expect(
          chargeStageOf(deviceState: 15, gun: 1, chargedThisPlugIn: charged),
          ChargeStage.none);
    });

    test('+243: климат до подключения — пак минус 12 В за окно перед вставкой',
        () {
      final c = CarLoadBeforePlug();
      // 27.11: пак разряд ~1.6 кВт, из них 12 В ~0.36 кВт; 120 с по секунде.
      for (var t = 0; t <= 120; t++) {
        c.feed(t * 1000, 1000000 + t * 1000, 1.6, 0.36);
      }
      c.freeze(121000, 1000000 + 121000);
      expect(c.frozen, isTrue);
      expect(c.climateKw, closeTo(1.24, 1e-9));
      expect(c.packMeanKw, closeTo(1.6, 1e-9));
      // Значение зафиксировано: новые отсчёты его не меняют.
      c.feed(130000, 1000000 + 130000, 5.0, 0.3);
      expect(c.climateKw, closeTo(1.24, 1e-9));
      c.reset();
      expect(c.frozen, isFalse);
      expect(c.climateKw, isNull);
    });

    test('+243: климат ниже нуля — 0', () {
      final c = CarLoadBeforePlug();
      for (var t = 0; t <= 90; t++) {
        c.feed(t * 1000, t * 1000, 0.3, 0.38);
      }
      c.freeze(91000, 91000);
      expect(c.climateKw, 0.0);
    });

    test('+243: голова проснулась на кабеле — климата нет', () {
      // Отсчётов перед вставкой нет вовсе.
      final empty = CarLoadBeforePlug()..freeze(5000, 5000);
      expect(empty.frozen, isTrue);
      expect(empty.climateKw, isNull);
      // Отсчёты до сна: монотонные часы стояли, настенные ушли на 8 часов.
      final slept = CarLoadBeforePlug();
      for (var t = 0; t <= 120; t++) {
        slept.feed(t * 1000, t * 1000, 1.6, 0.36);
      }
      slept.freeze(121000, 121000 + 8 * 3600 * 1000);
      expect(slept.climateKw, isNull);
    });

    test('+245: окно короче 15 с — климата нет', () {
      final c = CarLoadBeforePlug();
      for (var t = 0; t <= 10; t++) {
        c.feed(t * 1000, t * 1000, 1.6, 0.36);
      }
      c.freeze(11000, 11000);
      expect(c.frozen, isTrue);
      expect(c.climateKw, isNull);
    });

    test('+245: DC 02.12 — 26 с в P до вставки дают климат', () {
      // P 18:45:51, пистолет 18:46:17; пак 3.8 кВт, 12 В 0.36 кВт.
      final c = CarLoadBeforePlug();
      for (var t = 0; t <= 25; t++) {
        c.feed(t * 1000, 5000000 + t * 1000, 3.8, 0.36);
      }
      c.freeze(26000, 5000000 + 26000);
      expect(c.climateKw, closeTo(3.44, 1e-9));
      // Ровно 15 с покрытия — годится.
      final e = CarLoadBeforePlug();
      for (var t = 0; t <= 15; t++) {
        e.feed(t * 1000, t * 1000, 1.1, 0.36);
      }
      e.freeze(16000, 16000);
      expect(e.climateKw, closeTo(0.74, 1e-9));
    });

    test('+243: в окно идут только последние 120 с, буфер ограничен', () {
      final c = CarLoadBeforePlug();
      // 10 минут: первые 8 — климат 3 кВт, последние 2 — 1 кВт.
      for (var t = 0; t <= 600; t++) {
        c.feed(t * 1000, t * 1000, t <= 480 ? 3.36 : 1.36, 0.36);
      }
      c.freeze(600500, 600500);
      expect(c.climateKw, closeTo(1.0, 0.05));
    });
  });

  group('+245: DEVICE_STATE 5 — остановка, как 2', () {
    test('+245: DC 02.12 — 1 → 5 → пистолет вынут → 15', () {
      var charged = false;
      ChargeStage? step(double ds, double gun) {
        charged = nextChargedThisPlugIn(charged, deviceState: ds, gun: gun);
        return chargeStageOf(
            deviceState: ds, gun: gun, chargedThisPlugIn: charged);
      }

      expect(step(1, 3), ChargeStage.charging);
      expect(step(5, 3), ChargeStage.finished); // 19:11:51
      expect(charged, isTrue);
      expect(step(5, 1), ChargeStage.none); // 19:11:56, пистолет вынут
      expect(charged, isFalse);
      expect(step(15, 1), ChargeStage.none); // 19:12:01
    });

    test('+245: 5 ставит память подключения и без единицы', () {
      expect(nextChargedThisPlugIn(false, deviceState: 5, gun: 3), isTrue);
      expect(nextChargedThisPlugIn(false, deviceState: 5, gun: 1), isFalse);
      expect(chargeStageOf(deviceState: 5), ChargeStage.finished);
      // Кабель после 5 остался в порту — «закончена».
      expect(
          chargeStageOf(deviceState: 15, gun: 3, chargedThisPlugIn: true),
          ChargeStage.finished);
    });
  });

  group('+244: байт 0 = 4 только после пробуждения на кабеле', () {
    test('+244: повторная вставка AC на бодрствующей голове — не «закончена»',
        () {
      // Зарядка окончена, байт 0 = 4. Вынули: пистолет «нет» увиден.
      var charged = nextChargedThisPlugIn(true,
          deviceState: 15, gun: 1, ctrlByte0: 4, gunSeenOut: true);
      expect(charged, isFalse);
      // Вставили снова: DEVICE_STATE ещё 15, байт всё ещё 4.
      charged = nextChargedThisPlugIn(charged,
          deviceState: 15, gun: 2, ctrlByte0: 4, gunSeenOut: true);
      expect(charged, isFalse);
      expect(
          chargeStageOf(deviceState: 15, gun: 2, chargedThisPlugIn: charged),
          ChargeStage.plugged);
      // Зарядка пошла и кончилась — «закончена» по состояниям, как раньше.
      charged = nextChargedThisPlugIn(charged,
          deviceState: 1, gun: 2, ctrlByte0: 5, gunSeenOut: true);
      charged = nextChargedThisPlugIn(charged,
          deviceState: 15, gun: 2, ctrlByte0: 4, gunSeenOut: true);
      expect(charged, isTrue);
    });

    test('+244: голова проснулась на кабеле — байт 0 = 4 ставит «закончена»',
        () {
      expect(
          nextChargedThisPlugIn(false,
              deviceState: 15, gun: 2, ctrlByte0: 4, gunSeenOut: false),
          isTrue);
    });
  });
}
